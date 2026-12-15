# Filmytell OTT – Mini-Series Playback Verification Report

**Date:** 15 December 2026
**Branch:** `final_ott` (OTT User project; no branch created or switched; no source code modified)
**Test server:** `http://ec2-13-201-27-141.ap-south-1.compute.amazonaws.com:8080/ott/` (API list read from `/ott/v2/api-docs`, 783 paths)
**Audience:** project manager, frontend team, backend team

## 1. Executive summary

| Item | Status |
|---|---|
| New backend APIs on the test server | **Deployed:** `POST /anti-piracy/playback/prepare`, `GET /api/v2/mini-series/{id}/episodes`, `GET /api/forUser/public/Content/Detail` |
| Playback Preparation API in the app | **Not integrated.** No code in `final_ott` calls `/anti-piracy/playback/prepare` |
| v2 episodes API in the app | **Not integrated.** The player still uses `GET /api/shortsMaster/{id}` |
| Actual preloading level | **Episode posters only** (previous + next two). No playback URL, playlist, segment or player is prepared |
| Prepared-resource reuse | Not applicable (nothing prepared) |
| App base URL | **Production** (`https://filmytell.com/ott/`, hard-coded in `api_constant.dart`); the test server is only a commented-out line, so app builds do not reach the test server |
| Authenticated test-server verification | **Blocked:** no test account / test wallet / purchased Mini-Series credentials have been provided |
| Physical-device testing | **Not performed** (no device connected; only an emulator, which is pointed at production) |
| Public Content Detail (separate integration) | **Verified on the test server** against the app's parser (section 7) |
| Source files modified | None (this report only) |
| Production release readiness of preparation | **Not ready** – not implemented; design decision and backend clarification required (section 5) |

The statement that the Playback Preparation API has already been integrated is not supported by the source code: a search of `lib/` finds no `playback/prepare` or `v2/mini-series` reference, and `MINI_SERIES_VERTICAL_PLAYER_API.md` is not present on this machine. The three other listed improvements (neighbour poster preloading, background disposal of the previous player, reduced API calls) are implemented (commits `9d2f1e0`, 24 Nov, and `baadeec`, 14 Dec; see `FILMYTELL_MINI_SERIES_API_CHANGE_REPORT.md`).

## 2. Deployed contracts on the test server

Read from the test server's published API documentation on 15 Dec 2026. Authenticated calls were not made (no test account).

| API | Method & path | Request | Response (200) | Used by the app? |
|---|---|---|---|---|
| Mini-Series detail (v1) | `GET /api/shortsMaster/{id}?userId=` | path `id`, query `userId` | Series + parts **including media URLs** | **Yes** (open, refresh) |
| Mini-Series episodes (v2) | `GET /api/v2/mini-series/{id}/episodes` | path `id`; JWT required | `MiniSeriesEpisodeList`: `miniSeriesId, title, posterUrl, coinsPerPart, rentalDuration, totalEpisodes, freeEpisodes, ownedEpisodes, fullyOwned, episodes[]` with `episodeId, episodeNumber, sequence, title, thumbnailUrl, durationSec, coins, freePreview, purchased, locked, available, accessExpiresAt, liked, likes, views, previousEpisodeId, nextEpisodeId`. **No media URLs.** 401 not signed in; 404 not found / not approved | No |
| Mini-Series trending | `GET /api/shortsMaster/trending?lang=&page=&size=` | unchanged | unchanged | Yes |
| Purchase status | `GET /api/mini-series/{id}/purchase-status` | path `id` | untyped object | No (constant only) |
| Signed playback URL | `POST /anti-piracy/playback/signed-url` | `PlaybackUrlRequest`: `contentId, type, playbackUrl, platform, country, deviceId, deviceIntegrity{rooted, jailbroken, emulator}, authorizationType` | `PlaybackUrlResponse`: `signedUrl, playbackUrl, cookies, cookieHeader, hlsAuthorizationQuery, authorizationType, expiresAt, expiresAtEpochSeconds, sessionId, playbackMode, prepareOnly, attemptsUsed, attemptsRemaining, maxAttempts, audioTracks[], subtitleTracks[]` (+ `Server-Timing` header) | Yes (every episode) |
| Playback preparation | `POST /anti-piracy/playback/prepare` | Same `PlaybackUrlRequest`, `type=SHORT_PART`; `playbackUrl` optional | Same `PlaybackUrlResponse` with `playbackMode=PREPARE`, `prepareOnly=true`, `sessionId=null` | No |
| Playback activation | — | — | — | No separate endpoint. The contract says: "When the user scrolls to the episode, call /signed-url." `/signed-url` is the activation step |

**Contract rules for `/prepare` (backend documentation, verbatim meaning):**
- Runs every access check of `/signed-url`: account, approved Mini-Series, purchase / gift / free preview and rental validity, device binding and integrity.
- Creates no streaming session, records no analytics event, consumes no playback attempt, registers no view and never extends rental validity.
- Credentials expire after `anti-piracy.prepare.expiry-seconds` (default **60 s**).
- 400 `PREPARE_UNSUPPORTED_TYPE` for films/series; 403 when not entitled; **429 `PREPARE_LIMIT_REACHED` after 3 prepares of one episode in 10 minutes without starting it**.

**`/signed-url`:** starts real playback, creates a session and records `PLAYBACK_START`. Mini-Series (`SHORT_PART`) playback has **no attempt limit**. `playbackUrl` must be the episode's stored asset, else 403 `PLAYBACK_URL_MISMATCH`.

Unauthenticated probes (15 Dec): `GET /api/v2/mini-series/1/episodes` → 401 and `POST /anti-piracy/playback/prepare` → 401 "Unauthorized access. Please login again." (expected without a token). Response times and payloads of the authenticated calls: **Testing Pending** (test account required).

## 3. Current next-episode behaviour (`ShortsPlayerPage.dart`)

| Step requested | Current implementation |
|---|---|
| 1. Identify Episode 2 | Only for posters: `neighbourPosterIndexes(index, count)` → previous, next, next+1 |
| 2. Check Episode 2 eligibility for preparation | Not implemented |
| 3. Call Preparation API before the swipe | Not implemented |
| 4–5. Receive / prepare authorized resources | Not implemented |
| 6. Reuse prepared resources on swipe | Not applicable |
| 7. Avoid duplicate signed-URL / preparation requests | One `/signed-url` per episode open; never reused or prefetched (by design, comment in `_loadPart`) |
| 8. Next episode starts without unnecessary delay | Partly: the previous player is released in the background while `/signed-url` is requested; view count and detail refresh no longer block; the watermark loads in the background |

**Preloading level actually implemented:**

| Level | Implemented? |
|---|---|
| Episode poster | **Yes** – `precacheImage` for previous, next and next+1 episode thumbnails; the episode's own poster is shown while it loads |
| Playback URL / credentials | No |
| HLS playlist | No |
| Initial video segments | No |
| Prepared video player / buffer | No |

## 4. Episode scrolling and player lifecycle (code verification)

Verified by reading the code and the existing automated tests; **runtime verification on a device: Testing Pending.**

| Requirement | Mechanism in the code |
|---|---|
| Only the selected episode plays | Load generation counter (`_loadGeneration`) and `stale()` checks after every await; a superseded load stops (`result=superseded`) |
| Previous audio stops immediately | `_disposeActivePlayer` pauses both native and media_kit players before releasing them |
| Stale responses cannot load the wrong episode | Generation check before attaching media (`_loadSecureMedia` returns early when `generation != _loadGeneration`) |
| Rapid swipes | `_pendingIndex` queues the last requested episode; superseded loads are redone for the final index only |
| Safe controller release, no two decoders | `_releaseActivePlayerInBackground` + `_awaitPendingRelease` before a new decoder is created |
| Revisiting an episode | Signed URL requested again (required); view and detail refresh skipped if already viewed in the session |
| Leaving the screen | `dispose` releases the secure controller and the active player |
| Duplicate preparation requests | Not applicable (no preparation) |

Existing tests: `test/mini_series_playback_prep_test.dart`, `test/mini_series_engagement_test.dart` (pass in the 830-test suite run on 14 Dec 2026). The rapid-swipe trace from the 24 Nov emulator run shows a superseded load (`result=superseded total=18ms`) followed by the queued episode loading correctly.

**Not verified (requires runtime testing):** memory stability over a long session, frame drops, switching between Mini-Series, episode panel interaction, 20+ consecutive transitions.

## 5. Integrating `/prepare`: what the contract allows and the blocking design issue

The contract makes `/prepare` safe to call (no attempt, view, wallet or rental side-effects), but it limits how its result can be used:

1. **Credentials live 60 s** and `/prepare` can be called only 3 times per episode per 10 minutes.
2. **`/signed-url` must still be called on the swipe**; the prepared response has `sessionId=null` and is not a playback session.
3. The Android player (`video_player` / ExoPlayer) receives the CloudFront cookie header **once, when the controller is created**; it cannot switch to the `/signed-url` credentials later. A player pre-initialised with the 60-second prepare credentials would fail with HTTP 403 when it requests segments after those credentials expire — typically mid-episode (episodes on the test server average ~2 minutes; Mini-Series 1: 1,386 s over 11 parts).

Therefore the levels that are possible today without new player infrastructure are:

| Option | What it does | Benefit | Risk / cost |
|---|---|---|---|
| A. Prepare as an entitlement pre-check only | Call `/prepare` for the next episode near the end of the current one; on swipe call `/signed-url` as now | Locked/expired next episode known in advance (no failed start) | No measurable start-up gain; extra request per episode |
| B. Prepared player with credential hand-over | Pre-initialise the next player with prepare credentials; on swipe call `/signed-url` and switch the player to the new credentials | Near-instant start | Not possible with `video_player` headers; needs a player that supports runtime header updates or a local proxy injecting current cookies — significant new architecture |
| C. Prepared player, swipe within 60 s only | As B but only when the swipe happens inside the credential window, else rebuild normally | Instant start in the auto-next case | Playback can still hit 403 later in the episode unless the player is recreated with `/signed-url` credentials at the current position (visible rebuffer) |

**Questions for the backend team:**
- Can `/signed-url` credentials be issued with the same CloudFront policy/cookie names so that a player prepared with `/prepare` keeps working after activation, or can `/prepare` credentials be valid for the episode duration once `/signed-url` is called?
- Is the player allowed to render the first frames from prepared credentials before `/signed-url` returns, or must playback wait for it?
- Confirm the 60 s default and the 429 limit on the test server, and whether `Server-Timing` is available on `/prepare`.

**Recommendation:** decide between A (low effort, small benefit) and B (best experience, needs player work) after the backend answers. Option C is not recommended because of mid-episode 403 risk.

## 6. Security verification

| Check | Result | Evidence |
|---|---|---|
| Preparation consumes playback attempts | Not applicable to the app (not called). Contract: none; `SHORT_PART` has no attempt limit at all | Test-server API documentation |
| Preparation deducts wallet coins | Contract: no. App: not called | Documentation |
| Preparation auto-purchases a locked episode | Contract: returns 403 when not entitled. App: not called | Documentation |
| Preparation records a view | Contract: no | Documentation |
| Preparation bypasses rental expiry / entitlement | Contract: runs all `/signed-url` access checks; never extends rental | Documentation |
| Unauthorized playback URLs exposed | App requests credentials only for the episode being opened; none logged (sanitized trace tags) | `ShortsPlayerPage.dart`, `SecurityDebugLog` |
| Activation required | Yes – `/signed-url` on swipe (already the app's behaviour) | Documentation |
| Repeated preparation/activation double-charging | Not testable without a test account; contract states no wallet/attempt effect | Testing Pending |

**Existing issues found (not introduced by the performance work):**
1. Opening a locked episode with enough coins purchases it immediately without a confirmation dialog, and that `purchaseShort` call sends no idempotency key (`ShortsPlayerPage.dart` `_loadPart`). The test server's v2 contract exposes `locked`/`accessExpiresAt`, which would let the UI show a lock before any purchase.
2. The Mini-Series player does not enable Android screen-capture protection (the movie player does).
3. The v1 detail API used by the player returns media URLs for every part; the v2 episodes API returns none. Moving to v2 reduces the exposure of asset URLs and the payload.

## 7. Public Content Detail – verified on the test server

Anonymous calls, 15 Dec 2026, from a developer Mac:

| Request | HTTP | Time to first byte | Size |
|---|---|---|---|
| `type=MOVIE&id=16` | 200 | 47–177 ms | 2,749 B |
| `type=SERIES&id=9` | 200 | 39 ms | 2,636 B |
| `type=MINI_SERIES&id=1` | 200 | 35 ms | 884 B |
| `type=MOVIE&id=999999` | 404 `{"message":"Content unavailable"}` | 27 ms | 33 B |
| `type=MINI_SERIES&id=16` | 404 `{"message":"Content unavailable"}` | 28 ms | 33 B |
| `type=MOVIE&id=-1` | 400 `{"message":"Invalid type or ID"}` | 28 ms | 32 B |

All 19 documented fields are present with no extra fields. The app's parser (`PublicContentDetail.tryParse` / `toContent`) was run on the real responses:
- MOVIE 16: key `MOVIE_16`, 93 min, price 69.0, 5 cast, director mapped, `lastModified` 2026-11-05T08:06:51Z.
- SERIES 9: `durationSeconds: 0` → no runtime shown (not "0 min"), price 49.0, 21 cast.
- MINI_SERIES 1: type `MINI SERIES`, price null (coins per part 0.1 used), 23 min, no trailer.
- 404/400 bodies match the app's `unavailable`/`invalid` classification.
No poster or trailer URL contains a query string.

**Production still returns 401 for this endpoint** (checked 14 Dec); the app detects that and falls back.

## 8. Performance

| Measurement | With preparation | Without preparation | Notes |
|---|---|---|---|
| Mini-Series detail / episodes API time | Testing Pending | Testing Pending | Needs test account |
| Preparation API time | Not applicable | — | Not integrated |
| Signed URL time | Testing Pending | 1,251 ms first, 86–107 ms on swipes | Emulator debug build, production backend, 24 Nov 2026 |
| Swipe to player attached | Testing Pending | 732–1,284 ms | Same run |
| First frame after play | Testing Pending | 108–252 ms | Same run |
| Buffering, memory, frame drops, reuse rate | Testing Pending | Testing Pending | Needs device session |

The 500 ms target for a prepared episode cannot be assessed until preparation exists. Slow-network, interruption and 20–30-minute tests were not run.

## 9. Bugs identified and resolved

No source changes were made. Findings for decision:
- Preparation and v2 episodes APIs not integrated (premise mismatch).
- No build-time way to point the app at the test server (base URL is a constant).
- Existing issues 1–3 in section 6.

## 10. Remaining dependencies and next actions

| Owner | Action |
|---|---|
| Backend | Share `MINI_SERIES_VERTICAL_PLAYER_API.md`; answer the credential questions in section 5 |
| Backend / QA | Provide a test-server account with test wallet balance, a purchased Mini-Series and a locked episode, through the internal channel |
| Frontend | Add a build-time base-URL option (e.g. `--dart-define`) so test builds reach the test server without editing source |
| Product | Choose preparation option A or B (section 5) |
| Frontend | After the decision: integrate v2 episodes + `/prepare`, add the requested `MINI_SERIES_*` diagnostic tags, then run the scenario, security and long-session tests on a physical device |
| QA | Physical Android device; Wi-Fi / 4G / slow / high-latency / interruption profiles |

## 11. Modified source files

None. Files added: this report only.

## 12. Production release readiness

- Existing Mini-Series improvements (poster preloading, background player release, reduced calls): already in `final_ott`; device verification pending.
- Playback Preparation: **not ready** – not implemented; blocked on design decision, backend clarification and test credentials.
- No build, commit, push or deployment was made.
