# Filmytell OTT – Mini-Series (Vertical Drama) API Change Report

**Prepared:** 15 December 2026
**Branch:** `final_ott` (Android and Web), OTT User project
**Audience:** project manager, frontend team, backend team

## 1. Scope and sources

This report covers the frontend changes made to speed up Mini-Series loading, episode swiping and playback start-up. It was produced from the source code and Git history only; nothing was changed, committed or deployed.

| Commit | Date | Message (as written) | Mini-Series performance content |
|---|---|---|---|
| `9d2f1e0` | 24 Nov 2026 | "feat: add purchase invoice dialog and bump app version to 2.0.1" | First performance pass in `ShortsPlayerPage.dart` (+723/−185 lines) and `shorts_provider.dart` (+70/−16); test `test/mini_series_engagement_test.dart` |
| `baadeec` | 14 Dec 2026 | "feat: add public catalogue service, SEO prerender tools, and web fallback content lookup version 2.0.8+78" | Second performance pass in `ShortsPlayerPage.dart` (+107/−9 lines); test `test/mini_series_playback_prep_test.dart` |

The commit messages do not mention the Mini-Series work; the changes were identified from the diffs.

**Excluded (different tasks):** centralized API error handling (`a4c13d9`), playback-attempt / completion-counting work (`44db9e5`), public catalogue integration (Detail, Latest, TopTen – also in `baadeec`, documented in `Filmytell_OTT_API_Change_Report.pdf`), and the Android APK size optimisation.

**Key finding:** no Mini-Series endpoint, request parameter or response field was added, removed or renamed. The improvements come from **when and how often** existing APIs are called, from **not blocking** playback on non-essential calls, and from player and image handling. Two existing calls (view count and like/unlike) were also corrected to send the user's login token.

## 2. API change summary

| Sr. No. | API Name | HTTP Method | Endpoint | Request Changed | Response Changed | Change Type | Reason for Change |
|---|---|---|---|---|---|---|---|
| 1 | Mini-Series detail (series + episodes) | GET | `/api/shortsMaster/{id}?userId={userId}` | No | No | API call frequency optimized | The refresh after each episode was blocking playback and repeated on every revisit; it now runs in the background, once per newly viewed episode, 4 s after the view |
| 2 | Episode view count | POST | `/api/shortsMaster/part/{partId}/view` | Yes – Authorization header added | No | Request modified; API call frequency optimized | Was sent without the token (backend answers 401, so views were not recorded); now authenticated, sent once per episode per player session and no longer blocks the next swipe |
| 3 | Episode like / unlike | POST | `/api/shortsMaster/part/{partId}/like?userId=` and `/unlike?userId=` | Yes – Authorization header added | No | Request modified | Was sent without the token (401); duplicate taps sent duplicate requests |
| 4 | Wallet balance (used by the player) | GET | `/wallet/balance/{userId}` | No | No | API call frequency optimized | Was requested on every rebuild of the player page; now once when the page opens (and before a locked-episode purchase) |
| 5 | Signed playback URL | POST | `/anti-piracy/playback/signed-url` | No | No | No change | Still one signed session per episode, never reused or prefetched; navigation now unlocks when the player is attached instead of after every start-up step |
| 6 | Current watermark | GET | `/watermark/current` | No | No | No change | Same call; it no longer delays episode navigation (still loaded and shown) |
| 7 | Episode purchase (locked episode) | PUT | `/api/shortsMaster/purchaseShort?partId=&userId=` | No | No | No change | Unchanged in this task |
| 8 | Mini-Series listing (latest / by language) | GET | `/api/shortsMaster/latest?...` | No | No | No change | Only debug logging added |
| 9 | Mini-Series trending | GET | `/api/shortsMaster/trending?...` | No | No | No change | — |
| 10 | Mini-Series episode listing (v2) | GET | `/api/v2/mini-series/{id}/episodes` | — | — | No change (not integrated) | Not in production Swagger; contract document not available |
| 11 | Mini-Series purchase status | GET | `/api/mini-series/{id}/purchase-status` | — | — | No change (not called) | Constant exists but no screen calls it |
| 12 | Next-episode playback preparation | POST | `/anti-piracy/playback/prepare` | — | — | No change (not integrated) | Not deployed; next-episode preparation deliberately not built because it could consume playback attempts |
| 13 | Playback activation | — | — | — | — | Not implemented | No such API or code |
| 14 | Playback attempt (completion counting) | POST | `/anti-piracy/playback/completion/...` | No | No | No change | Separate task; `PLAYBACK_COMPLETION_COUNTING` remains off by default |
| 15 | Public Content Detail | GET | `/api/forUser/public/Content/Detail` | — | — | Not part of this task | Integrated in the public catalogue task; not used by the Mini-Series player |
| 16 | Public Latest Content | GET | `/api/forUser/public/Content/Latest` | — | — | Not part of this task | Changed in the public catalogue task (web landing only) |
| 17 | Public Top Ten Content | GET | `/api/forUser/public/Content/TopTen` | — | — | Not part of this task | Changed in the public catalogue task (web landing only) |

APIs 3 and 4 were not in the requested list; they are included because they were actually changed in the same work.

## 3. Detailed changes

### 3.1 Mini-Series detail – `GET /api/shortsMaster/{id}?userId={userId}`

- **Authentication:** Yes (Bearer token, unchanged).
- **Purpose:** series metadata and the episode list with per-episode access flags (`locked`, `purchased`, `freePreview`), coins, likes, views and video URLs.
- **Screen:** Mini-Series player (`ShortsPlayerPage`).

**Previous request** (before `9d2f1e0`): `GET /api/shortsMaster/{id}?userId={userId}` with `Authorization: Bearer <token>`. Called on page open, **after every episode load (awaited before the episode was marked current)**, after a purchase and after like/unlike.

**Updated request:** identical URL, parameters and headers. Called on page open, after a purchase, after like/unlike, and – in the background – **4 s after a view is newly recorded** (`viewRefreshDelay`). Revisiting an episode already viewed in the session makes no request. Episode metadata on swipe is read from the detail already in memory.

**Previous / updated response:** unchanged. Fields read by the app (`ShortDetailModel`, `ShortPart`): `id, title, description, posterUrl, category, creatorName, languageList, coinsPerPart, totalParts, rentlDuration, likeCount, viewCount, hasFullSeriesGiftAccess, parts[]`; per part: `partId, partNumber, videoUrl, thumbnail, durationSec, coins, locked, purchased, freePreview, likes, liked, views, nextPartId, autoPlayNext`. A sample JSON from before the change was not captured, so a historical response sample is unavailable.

**Exact changes:** no parameters or fields added, removed or modified; no data-type, pagination or authentication change. Error handling for this call was changed in a separate task (`a4c13d9`).

### 3.2 Episode view count – `POST /api/shortsMaster/part/{partId}/view`

- **Authentication:** Yes (backend answers 401 without a token).
- **Screen:** Mini-Series player, after an episode starts.

**Previous request:** `POST /api/shortsMaster/part/{partId}/view`, sent with `http.post` and **no Authorization header**; awaited before the episode was marked as current; sent on every episode load.

**Updated request:** same URL and method, sent through `ApiHelper.postApi` with `Authorization: Bearer <token>`; no body. Sent once per episode per player session, in the background, with an 8 s timeout.

**Response:** unchanged (`{"success": true|false, ...}`); the app now also checks that the body is a JSON object.

**Exact changes:** Authorization header added (authentication change). Call frequency reduced. No parameter or response field changes.

### 3.3 Episode like / unlike – `POST /api/shortsMaster/part/{partId}/like|unlike?userId={userId}`

**Previous request:** sent with `http.post`, no Authorization header; repeated taps sent repeated requests.
**Updated request:** same URLs; sent through `ApiHelper.postApi` with the token; a second like/unlike is ignored while one is in flight.
**Response:** unchanged. **Exact changes:** Authorization header added; duplicate requests prevented.

### 3.4 Wallet balance – `GET /wallet/balance/{userId}`

**Previous:** called inside the player page's `build()`, i.e. on every rebuild (progress updates, control visibility, swipes).
**Updated:** called once after the page's first frame, and when opening a locked episode (to check coins before purchasing). Request and response unchanged.

### 3.5 Signed playback URL and watermark (unchanged requests)

- `POST /anti-piracy/playback/signed-url` (type `SHORT_PART`): still requested for **every** episode open, never prefetched or reused; entitlement, device, rental-expiry and attempt checks are the backend's, unchanged.
- `GET /watermark/current`: still requested and displayed; the player no longer waits for it before unlocking episode navigation (`Future.any` of start-up and player attachment).
- Device registration (`POST /anti-piracy/devices`) remains once per app session.

## 4. Why the changes reduce loading time

| Change | Effect on loading | Duplicate calls removed | Smaller responses | Caching / pagination | Episode preloading | Frontend or backend |
|---|---|---|---|---|---|---|
| Detail refresh moved off the critical path, deferred 4 s, once per new view | The next episode starts without waiting for a detail round trip; first video segments are not competing for bandwidth | Yes (no refresh on revisits) | No | In-memory reuse of the loaded series detail for episode metadata | No | Frontend |
| View count once per episode, non-blocking, authenticated | Swipe no longer waits for the view request; views are now actually recorded | Yes | No | — | No | Frontend |
| Wallet balance once per page | Removes repeated requests during playback | Yes | No | — | No | Frontend |
| Like/unlike single-flight, authenticated | Prevents duplicate requests; likes now recorded | Yes | No | — | No | Frontend |
| Navigation unlocks when the player attaches (watermark loads in background) | Faster swipe readiness | No | No | — | No | Frontend |
| Previous player released in the background while the next signed URL is requested; released before the next decoder starts | Removes release time from each swipe; never two decoders at once | — | — | — | No | Frontend (no API) |
| Neighbour posters precached (previous + next two); episode poster shown while loading | Visual continuity on swipe | — | — | Image cache | Posters only, no video | Frontend (public poster URLs already in the detail response) |

No backend performance change is part of this work. No response became smaller. No pagination was added. **No video preloading** was implemented.

### Measurements

No measurement exists from before the first pass, so no before/after comparison can be given.

| API / step | Previous | Current (observed) | Improvement % | Previous API calls | Current API calls |
|---|---|---|---|---|---|
| Series detail on open | Testing Pending | 845 ms (1 run) | Testing Pending | 1 | 1 |
| Signed playback URL | Testing Pending | 1,251 ms first episode; 86–107 ms on swipes | Testing Pending | 1 per episode | 1 per episode |
| Episode ready (player attached) | Testing Pending | 4,573 ms first episode; 732–1,284 ms on swipes | Testing Pending | — | — |
| First frame after play | Testing Pending | 108–252 ms | Testing Pending | — | — |
| Detail refresh after view | Testing Pending | 369–568 ms (now in background) | Testing Pending | 1 per episode load (blocking) | ≤ 1 per newly viewed episode (background) |
| Wallet balance | Testing Pending | Testing Pending | Testing Pending | 1 per rebuild | 1 per page open (+1 for a locked episode) |

Current values: Android emulator, debug build, after the first pass, 24 Nov 2026 (`[MINI_SERIES_*]` trace logs). The second pass (`baadeec`: 4 s deferral, background release, poster precache) has **not** been measured. Release-build and physical-device timings are Testing Pending.

## 5. API call sequences

"Detail" = `GET shortsMaster/{id}`; "Signed URL" = `POST anti-piracy/playback/signed-url`; "Watermark" = `GET watermark/current`; "View" = `POST shortsMaster/part/{id}/view`; "Balance" = `GET wallet/balance/{userId}`; "Purchase" = `PUT shortsMaster/purchaseShort`.

| Scenario | Previous sequence (before 24 Nov) | Updated sequence (current `final_ott`) |
|---|---|---|
| Open Mini-Series page | Detail → Balance on every rebuild → first episode (below) | Detail → Balance once → first episode (below); posters of episodes 2–3 precached |
| Open an accessible episode | Signed URL + Watermark (awaited) → View (no token, 401) awaited → Detail awaited → episode marked current | Signed URL (+ Watermark in background) → episode marked current when the player attaches → in background: View (authenticated) → wait 4 s → Detail |
| Swipe to next episode | Stop old player (awaited) → as "accessible episode" (all steps blocking) | Old player released in background while Signed URL is requested → released before the new decoder → as above; posters of neighbours precached |
| Swipe to previous episode | Same as next, including View + Detail again | Same as next; View and Detail **skipped** if already viewed in this session |
| Open a locked episode | Balance → (enough coins) Purchase → Detail → Signed URL + Watermark → View → Detail | Balance → (enough coins) Purchase → Detail → Signed URL (+ Watermark) → View → 4 s → Detail. Unchanged business flow |
| Resume an already purchased episode | As "accessible episode" | As "accessible episode"; access comes from the `purchased` flag in the detail and is enforced by the backend on Signed URL |

## 6. Security and business-rule verification

- **Purchase validation:** locked episodes still go through the balance check and `purchaseShort`; access flags come only from the authenticated detail response. Unchanged.
- **Rental expiry / entitlement / playback attempts:** enforced by the backend on each Signed URL request; one request per episode open, never prefetched, cached or reused (`ShortsPlayerPage.dart` comment at the signed-session creation). Attempt-limit handling in `SecurePlaybackController` is unchanged.
- **Anti-piracy:** signed URLs, CloudFront headers and the watermark overlay remain in place; the watermark is still fetched and rendered.
- **No wallet deductions or attempts are triggered by preloading** – only public poster images are precached.
- **Existing behaviour noted (not introduced by this work):** opening a locked episode with sufficient coins purchases it without a confirmation dialog, and that purchase call sends no idempotency key. The Mini-Series player does not enable Android screen-capture protection (the movie player does).

## 7. Final summary

| Item | Value |
|---|---|
| Total APIs analyzed | 17 |
| Newly integrated APIs | 0 |
| Modified API requests | 2 (view count, like/unlike: Authorization header added) |
| Modified API responses | 0 |
| API calls optimized (frequency / blocking) | 4 (series detail, view count, wallet balance, like/unlike) |
| APIs removed or replaced | 0 |
| No change in this task | 13 (including 3 not integrated / not implemented and 3 changed only in the separate public catalogue task) |

**Frontend changes completed:** deferred, de-duplicated detail refresh; authenticated, once-per-episode view count; single-flight authenticated likes; wallet balance once per page; non-blocking watermark; background player release; poster precaching and episode-poster placeholder.

**Backend dependencies:**
- `GET /api/v2/mini-series/{id}/episodes` and `POST /anti-piracy/playback/prepare` – not deployed; contract document `MINI_SERIES_VERTICAL_PLAYER_API.md` not available.
- Confirmation that view and like endpoints count correctly now that requests are authenticated.
- Server-side idempotency for `purchaseShort` (the frontend supports an `idempotencyKey` parameter but the swipe purchase does not send one).

**Pending testing:**
- Before/after timing on release builds and physical devices (current figures are a single emulator debug run).
- Measurement of the second pass (14 Dec).
- Rapid-swipe, memory and long-session tests on low-end devices.
- Verification on production that views and likes are now recorded.

**Modified source files (Mini-Series performance work only):**
- `lib/app/pages/shorts page/component/ShortsPlayerPage.dart` (`9d2f1e0`, `baadeec`)
- `lib/app/provider/shorts_provider.dart` (`9d2f1e0`)
- `test/mini_series_engagement_test.dart` (`9d2f1e0`, new)
- `test/mini_series_playback_prep_test.dart` (`baadeec`, new)

No tokens, signed playback URLs or user data are included in this report.
