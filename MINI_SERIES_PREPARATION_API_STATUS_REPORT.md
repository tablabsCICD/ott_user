# Mini-Series Playback Preparation & V2 Episodes API – Integration Status

Date: 15 Dec 2026 · Branches: `final_ott` (`ott_user`), `final_iOS` (`ott_wt_ios`) · Nothing committed, pushed or deployed.
This report resolves the discrepancy between "frontend integration completed" and the synchronization report's "not integrated". It builds on `FILMYTELL_MINI_SERIES_PLAYBACK_VERIFICATION_REPORT.md` (same folder, earlier today).

## 1. Answer

| Question | Finding |
|---|---|
| Are the APIs deployed on the test server? | **Yes.** The test server's `/ott/v2/api-docs` lists `POST /anti-piracy/playback/prepare`, `GET /api/v2/mini-series/{id}/episodes` and `GET /api/v2/mini-series/cache-stats` (783 paths). Live probes return 401 without a token (TTFB about 25 ms). |
| Are they on production? | **No.** Production lists 779 paths and none of these three. Production also returns 401 for both URLs, but only because authentication runs before routing, so that 401 does not mean they exist. |
| Is the frontend integration anywhere? | **No.** Searched: all 9 worktrees (current files and uncommitted changes), every local and remote branch (`git log --all -G`), all 7 stashes, `ott_user_size_builds`, `backend_handoff`, `android_release`, `web_deploy`. The only hits are the unrelated local method `_preparePlayback()` and doc comments. |
| Does the Android app call them at runtime? | **No.** The compiled release `libapp.so` (final_ott, 15 Dec) contains `anti-piracy/playback/signed-url` (2) and `api/shortsMaster/` (7), but `playback/prepare` 0 times and `v2/mini-series` 0 times. Code that is not in the binary cannot be called. |
| Where does "integration completed" come from? | No source supports it. `backend_handoff/MINI_SERIES_PLAYBACK_BACKEND_SPEC.md` (14 Dec) is the frontend's **proposal** to backend; the backend has since built its own variant. The referenced `MINI_SERIES_VERTICAL_PLAYER_API.md` is not on this machine. The earlier improvements (neighbour poster preloading, background player release, fewer API calls) are real and are probably what was reported as "done". |

**Actual preloading today: episode posters only** (previous, next, next+1). No credentials, playlist, segment or player is prepared for the next episode.

## 2. Contracts verified against the test server (published schema, 15 Dec)

| API | Contract |
|---|---|
| `GET /api/v2/mini-series/{id}/episodes` | JWT. Returns `MiniSeriesEpisodeList {miniSeriesId, title, posterUrl, coinsPerPart, rentalDuration, totalEpisodes, freeEpisodes, ownedEpisodes, fullyOwned, episodes[]}`. Each episode: `episodeId, episodeNumber, sequence, title, thumbnailUrl, durationSec, coins, freePreview, purchased, locked, available, accessExpiresAt, liked, likes, views, previousEpisodeId, nextEpisodeId`. **No media URLs.** 401 / 403 / 404 (not found or not approved). Metadata up to 60 s old; ownership always current. |
| `POST /anti-piracy/playback/prepare` | Same body as `/signed-url` (`PlaybackUrlRequest`), `type=SHORT_PART`, `playbackUrl` optional. Runs every `/signed-url` access check. Creates **no session, no analytics event, no attempt, no view, no rental extension**. Returns `PlaybackUrlResponse` with `playbackMode=PREPARE`, `prepareOnly=true`, `sessionId=null`. Credentials valid for **60 s** (`anti-piracy.prepare.expiry-seconds`). Errors: 400 `PREPARE_UNSUPPORTED_TYPE`, 403 not entitled, **429 `PREPARE_LIMIT_REACHED` after 3 prepares of one episode in 10 minutes**. `/signed-url` must still be called when the user reaches the episode. |

Authenticated responses, timings and side effects: **Testing Pending.** No staging account is available on this machine. `tool/mini_series_api_probe.sh` (section 4) runs all of these checks as soon as one is.

## 3. Why "real" next-episode preparation was not wired in

The player passes the CloudFront credentials to the native player **once, as HTTP headers, when the controller is created** (`VideoPlayerController.networkUrl(httpHeaders: …)`; media_kit sets mpv `http-header-fields`). If the next episode's player were pre-built with `/prepare` credentials, it would keep sending those 60-second credentials for the whole episode and fail with **403 about one minute into playback** (episodes average about 2 min). The app's credential-refresh path recreates the player at the current position, which causes a visible rebuffer. Calling `/signed-url` on the swipe returns new credentials, but the prepared player cannot adopt them.

The options are therefore:

| Option | Delivers | Needs |
|---|---|---|
| **A. Pre-check only** (call `/prepare` for the next episode while the current one plays; play via `/signed-url` as now) | Knows in advance whether the next episode is locked or expired. **No video is prepared; no measurable start-up gain** | Frontend only; costs 1 request per episode; must respect the 429 limit |
| **B. Prepared player** (pre-build the next player with prepare credentials, call `/signed-url` on the swipe, play instantly) | Near-instant episode start (the real goal) | **Backend change**: once `/signed-url` is called for a prepared episode, the credentials already given to the player must stay valid for the episode's duration. Either `/prepare` issues the same CloudFront policy/cookies that `/signed-url` would, or `/signed-url` extends them. A runtime header update in the player is the alternative, but it is unproven for open HLS streams. |

Recommendation:
1. Ask the backend for the B change above. It is a small change to the expiry and policy of credentials already issued only to entitled users.
2. Then integrate B together with the v2 episodes list (which removes media URLs from the payload and enables a lock indicator before any purchase).
3. Option A alone is not worth its request cost. A is the right fallback only if the product wants the lock pre-check.

**This choice is yours to make.** I did not wire either option into the player, so nothing untested reaches users.

## 4. Changes made

| File | Branch | Change |
|---|---|---|
| `lib/app/core/constant/api_constant.dart` | final_ott | Build-time backend selection `--dart-define=FILMYTELL_API_ENV=production\|test`. **Release builds default to production**; debug and profile keep the test server exactly as the existing uncommitted edit did (that edit is preserved pending confirmation of its environment). All endpoints still derive from `baseUrl`. |
| `lib/app/core/constant/api_constant.dart` | final_iOS | Same mechanism. Default stays production in every mode (unchanged behavior). `test` is honored only in debug and profile, never in a release (App Store) build. |
| `test/api_environment_test.dart` | both | Pins each branch's default and that endpoints follow `baseUrl`. |
| `tool/mini_series_api_probe.sh` | final_ott | Contract, timing and side-effect probe for both APIs. Covers: v2 field check, no media URLs, next/previous chain; prepare on accessible and locked episodes; 429 after 3; master playlist reachable with prepared credentials and expired after 70 s (`CHECK_EXPIRY=1`); wallet balance, views and lock state unchanged afterwards. It refuses production, takes the token from the environment, prints no tokens, cookies or signed URLs, and never buys, signs a URL or records a view. |
| `MINI_SERIES_PREPARATION_API_STATUS_REPORT.md` | final_ott | This report. |

Not changed: player, purchases, Apple IAP, gifting (still disabled on iOS), any API contract.

## 5. Verification

| Check | Result |
|---|---|
| Test-server contracts (schema) | PASS: match the documented contract (section 2) |
| Authenticated contract, timings, side effects | **Testing Pending** (staging account) |
| Android release APK, default (arm64) | PASS: compiled Dart has the test host **0** times and production 31 times |
| Android release APK, control build with `FILMYTELL_API_ENV=test` | Test host 31, production 0. This proves the scan detects the host. The default APK was rebuilt afterwards so no test-server APK is left in `build/` |
| iOS release build (unsigned, final_iOS) | PASS: built 71.8 MB. Compiled Dart has the test host **0** times and production 26 times |
| final_ott `flutter test` | 833/833 with `FILMYTELL_API_ENV=production`. With the debug default (test server), 1 failure: `responsive_poster_system_test` "Resolves relative paths with base URL", which expects https but the test server is http. This predates my change: it follows from the existing `api_constant.dart` edit |
| final_iOS `flutter test` | 873/873 |
| Analyzer (changed files) | No new issues (1 pre-existing info on a line that only moved) |
| Playback performance with preparation (Android and iOS) | **NOT TESTED**: preparation not integrated; no staging account or device session |

## 6. Release blockers and next actions

1. **Backend:** answer the credential-lifetime change for Option B (section 3). Confirm the 60 s expiry and the 429 limit on the test server. Production deployment of both endpoints is still to come.
2. **QA / backend:** a staging account via the internal channel, with test wallet balance, a purchased Mini-Series (10+ parts), one locked part and one gifted series. Then run `tool/mini_series_api_probe.sh`.
3. **Product:** choose Option B (recommended) or A.
4. **Environment:** confirm what the `api_constant.dart` edit was for. Release builds are now safe either way. For store builds, pass `--dart-define=FILMYTELL_API_ENV=production` explicitly in the release command.
5. **iOS test builds against the test server** need a debug-only ATS exception for `ec2-13-201-27-141…` (plain HTTP). The current ATS exception is for an older host. Not added; it must not ship in the App Store build.
6. Existing issues from the earlier report still open:
   - a locked episode is purchased on swipe without confirmation, and `purchaseShort` is sent with no idempotency key;
   - the Mini-Series player has no Android screen-capture protection.
