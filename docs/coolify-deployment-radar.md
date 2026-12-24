# Coolify Deployment Radar

## API contract

The provider uses native `URLSession` GET requests against the configured HTTPS origin:

- `GET /api/v1/resources` to discover accessible applications from the resource `uuid` and `type` fields.
- `GET /api/v1/deployments` to get currently running deployments.
- `GET /api/v1/deployments/applications/{uuid}?skip=0&take=25` to find deployments that started and finished between polls.
- `GET /api/v1/deployments/{deployment_uuid}` when a previously active deployment is absent from both the active list and recent application history.

Application UUID discovery is refreshed every 60 seconds and reused between polls. The global active-deployment list and each discovered application's first 25 history entries are still checked on every configured poll. A stale application UUID that returns `404` triggers a discovery refresh and one retry in the same poll. Requests within a poll remain bounded to four concurrent application-history requests.

Coolify requires `Authorization: Bearer <token>`. Use a token with `read` permission and the narrowest project, environment, or resource access that covers the applications to monitor. On self-hosted Coolify, API access must be enabled and the app's source address must satisfy the instance IP allowlist when configured. The provider never sends deployment, cancellation, restart, write, or delete requests.

The app decodes only deployment UUID, application ID, status, creation time, and resource UUID/type. It does not call log endpoints or request `read:sensitive` access. Coolify's deployment list and history response schemas include fields such as `logs`, configuration snapshots, and diffs; the API documents no field projection for these endpoints. The HTTP client receives and buffers the whole JSON response before decoding the small DTO, so unused fields still consume network bandwidth and temporary memory. With a read-only token, sensitive values are redacted by Coolify. A token with broader permissions could cause those extra fields to be present in the HTTP response even though ShortDock ignores them. This is an API limitation, so use a dedicated `read`-only token.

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

The API exposes status as a string. The client does not infer success from disappearance or map an unrecognized value to success. If an active deployment disappears from both lists, the provider reads its deployment record. A `404` becomes an unknown state and remains visible for investigation.

On the first successful poll, the provider establishes a baseline and marks historical failures as already acknowledged. Later active-to-terminal transitions are deduplicated by deployment UUID. History records with a creation time after the baseline can reveal fast deployments that begin and finish within one polling interval.

The documented history endpoint accepts `skip` and `take`, but the current API docs do not promise record ordering or retention. ShortDock reads the first 25 records per accessible application on each poll. A deployment can be missed if it falls outside that page before the next poll, if history is pruned, or if Coolify omits a creation time for an unobserved terminal deployment. The active-list endpoint plus UUID lookup protects deployments already seen as active, but it cannot recover events that are absent from all documented history responses. These are API limits, not silently substituted success heuristics.

The 60-second discovery cache means a newly added application may take up to 60 seconds to enter per-application history polling. A fast deployment on that application can still be found by the first history request after discovery if it remains in the endpoint's first 25 records. It can be missed if it falls outside that page or history has been pruned before discovery refresh and it did not overlap a global active-list poll. Deployments still running at any active-list poll are observed globally. The configured 10-second poll cadence already leaves a short interval in which a fast deployment could start and finish; the longer discovery interval extends that risk only for newly added applications.

At the default 10-second polling interval, a successful poll with `N` known applications uses `2 + N` GETs on discovery refresh and `1 + N` GETs on cached polls. Each previously active deployment missing from both the active list and history adds one explicit detail lookup. Without extra detail lookups, expected daily requests are:

| Applications | Before cache | With 60-second discovery cache |
| ---: | ---: | ---: |
| 1 | 25,920 | 18,720 |
| 10 | 103,680 | 96,480 |
| 25 | 233,280 | 226,080 |
| 50 | 449,280 | 442,080 |

These are calculated from 8,640 polls/day and 1,440 discovery refreshes/day. They are fixture-verified request counts, not production traffic observations. On an outage, the first retry waits the configured interval, then the interval doubles up to five minutes. A successful reconnect starts polling immediately and reuses the in-memory discovery cache until its 60-second expiry.

## Runtime and storage

One connection monitor and one asynchronous polling loop are shared by every key and page using the same connection ID. Requests within a poll are bounded to four concurrent application-history requests, use finite timeouts, and do not block HID input. Polling stops while the physical device is disconnected and starts a fresh poll after reconnect. Failures use exponential backoff capped at five minutes.

Connection configuration is stored in `Connections.json`; API tokens are stored in macOS Keychain. Deployment IDs, lifecycle state, unacknowledged failures, baseline time, and last successful synchronization are persisted separately in `CoolifyDeployments.json`. Portable backups and pre-import recovery snapshots include this non-secret deployment state as well as connection settings, but never credentials. A restored connection without its Keychain item asks for the token again.

The LCD renderer returns no replacement bitmap for confirmed idle, so ShortDock keeps the key's original configured artwork. Other states render at 64 × 64 on a pure black background. Unacknowledged failures take precedence over active deployments, recent success, and transient Spotify or system-volume overlays.
