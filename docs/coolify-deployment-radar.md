# Coolify Deployment Radar

## API contract

The provider uses native `URLSession` GET requests against the configured HTTPS origin:

- `GET /api/v1/deployments` on the configured active polling interval (10 seconds by default) to find running deployments.
- `GET /api/v1/resources` every five minutes to discover accessible applications from the resource `uuid` and `type` fields.
- `GET /api/v1/deployments/applications/{uuid}?skip={offset}&take=25` every five minutes for historical reconciliation.
- Up to four `GET /api/v1/deployments/{deployment_uuid}` requests during an active poll when tracked deployments are no longer in the global active list.

The three schedules are independent and share the connection lifecycle. There is at most one active-list, one discovery, and one history request in flight per connection. History pages are fetched one at a time with a 100 ms gap between requests. If discovery changes the application set, history reconciliation restarts with that set so a newly discovered application's history is not delayed until the next five-minute boundary. Disconnection cancels all three schedules; reconnect performs an immediate active poll and discovery, then resumes history reconciliation.

Coolify requires `Authorization: Bearer <token>`. Use a token with `read` permission and the narrowest project, environment, or resource access that covers the applications to monitor. On self-hosted Coolify, API access must be enabled and the app's source address must satisfy the instance IP allowlist when configured. The provider never sends deployment, cancellation, restart, write, or delete requests.

The app decodes only deployment UUID, application ID, status, creation time, and resource UUID/type. It does not call log endpoints or request `read:sensitive` access. Coolify's deployment list and history response schemas include fields such as `logs`, configuration snapshots, and diffs; the API documents no field projection for these endpoints. The HTTP client buffers the complete JSON response before decoding the small DTO, so unused fields still consume network bandwidth and temporary memory. With a read-only token, sensitive values are redacted by Coolify. A token with broader permissions could cause those extra fields to be present in the response even though ShortDock ignores them. Use a dedicated read-only token.

Official references: [API authorization](https://coolify.io/docs/api/authorization), [API permissions](https://coolify.io/docs/api/permissions), [resources list](https://coolify.io/docs/api/endpoints/resources/list-resources), [active deployments](https://coolify.io/docs/api/endpoints/deployments/list-deployments), [application deployment history](https://coolify.io/docs/api/endpoints/deployments/list-deployments-by-app-uuid), [deployment lookup](https://coolify.io/docs/api/endpoints/deployments/get-deployment-by-uuid), and [deployment lifecycle overview](https://coolify.io/docs/applications/deployments/overview).

## Lifecycle and detection

Known API status values map as follows:

| API status | Radar state |
| --- | --- |
| `queued` | queued / active |
| `in_progress` | running / active |
| `finished` | successful terminal state |
| `failed` | failed terminal state |
| `cancelled-by-user` | cancelled terminal state |
| Any other value | unknown |

The API exposes status as a string. The client does not infer success from disappearance or map an unrecognized value to success. When a tracked active deployment disappears from the global active list, ShortDock fetches that deployment record during the active poll. A `404` becomes an unknown state with terminal confirmation still pending, so ShortDock retries it on later active polls. A returned terminal status is recorded explicitly.

On the first successful observation, the provider establishes a baseline and marks historical failures as already acknowledged. Later active-to-terminal transitions are deduplicated by deployment UUID. Historical records with a creation time after the baseline can reveal fast deployments that start and finish between active polls. Repeated active and historical records update the same persisted deployment entry.

The history endpoint accepts `skip` and `take`. ShortDock requests further pages while a page is full and uses `count` as an additional indication that records remain. A full page is followed by another request even if `count` appears to equal 25, so a final short or empty page confirms the boundary. Each reconciliation is capped at 200 history GETs. If the budget is reached, applications with unfinished pages are marked incomplete and the connection is shown stale; that pass is not presented as complete. A `404` for a cached application is also marked incomplete and reconsidered after application discovery.

Coolify does not document stable ordering or retention for history results. Offset pages may shift if deployments are inserted while a scan is running. A 200-request pass that cannot reach the end is explicitly incomplete, but the next pass starts at offset zero; records deeper than the budget may remain undiscovered. Pruned records and terminal records without useful creation times can also prevent notification classification. An unrecognized status remains unknown. These conditions are not treated as success.

Short-lived deployments can be missed by active polling when they start and finish between two global active-list requests. Historical reconciliation is intended to find them later. Existing applications are reconciled on a five-minute cycle. A newly added application is discovered within up to five minutes and included in a history pass immediately after discovery. That leaves up to about five minutes of discovery delay plus the time needed for the history scan. The configured active interval limits detection latency for deployments that remain active through a poll.

At the default 10-second active interval, the estimates below assume each application fits in one history page (fewer than 25 rows), no terminal detail lookups, and uninterrupted schedules:

| Applications | Previous audit: discovery every 60 seconds, history each active poll | Independent five-minute history |
| ---: | ---: | ---: |
| 1 | 18,720 | 9,216 |
| 10 | 96,480 | 11,808 |
| 25 | 226,080 | 16,128 |
| 50 | 442,080 | 23,328 |

The optimized estimate is `8,640 active GETs + 288 discovery GETs + 288 × application count` per day. If each application needs two history pages per reconciliation, 50 applications use about 37,728 GETs/day. The 200-history-request budget gives a ceiling of 66,528 GETs/day before terminal detail lookups. Each active poll also caps terminal lookups at four and rotates through pending deployments, limiting extra terminal traffic to 34,560 detail GETs/day while allowing a large pending set to progress over successive cycles. An active deployment that remains listed adds no per-application active request. A `404` remains unknown and is retried at the active cadence.

The request estimates are based on fixture counts and schedule arithmetic, not production traffic. Coolify exposes no documented history-ordering or retention guarantee. The endpoint also includes logs and configuration data that ShortDock ignores, and it offers no documented field projection; those unused bytes still cross the network.

## Runtime and storage

One monitor is shared by every key and page using the same connection ID. Its three asynchronous schedules are independent of physical input handling, and each loop is single-flight. The combined per-connection in-flight request bound is three; history requests are serialized and spaced by 100 ms. Requests use an eight-second request timeout and a 15-second resource timeout. Failures use exponential backoff capped at five minutes. HTTP 429 responses parse `Retry-After` and establish a shared connection cooldown; if the header is absent, ShortDock waits 60 seconds.

Polling stops while the physical device is disconnected. Reconnection starts active polling and discovery immediately; history follows as soon as application IDs are available. Deployment IDs, lifecycle state, unacknowledged failures, baseline time, and last successful synchronization are persisted in `CoolifyDeployments.json`. A newly verified failure also stores its five-second feedback deadline, so polling cannot restart its timer and a restart cannot replay it after expiry. Older persisted failure records have no feedback deadline and remain available as history. Portable backups and pre-import recovery snapshots include this non-secret deployment state and connection configuration, but never credentials. Tokens stay in macOS Keychain.

The global overlay leaves the configured artwork in place when no fresh active deployment or unexpired verified outcome exists. It shows active deployments while confirmed active, then temporary green success or red failure feedback. Success lasts for the configured duration (five seconds by default); failure lasts five seconds. Expiry restores the latest configured artwork without waiting for another Coolify poll. Unknown, stale, and disconnected monitoring states do not occupy the global overlay. Active deployments take priority when they overlap terminal feedback, and temporary verified failures take priority over Spotify or system-volume overlays until their deadline. Historical failures remain in deployment history and do not replay through the global overlay. A key configured directly as the Coolify Live Tile can still show its own retained failure history.
