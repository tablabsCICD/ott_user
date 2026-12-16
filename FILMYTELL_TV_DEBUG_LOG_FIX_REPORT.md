# Filmytell Android TV: Debug-Log Issues Report

Branch `final_tv` (worktree `ott_wt_ios`). Date: 15 Dec 2026. Nothing was committed, pushed or deployed.
The pasted request mentioned attached logs, but none arrived. Evidence below comes from the Android TV emulator's own log (`adb logcat`), the code, and live server checks.

## 1. Root causes and fixes

| # | Issue | Root cause | Fix | Status |
|---|---|---|---|---|
| 1 | Errors reference `ott_wt_ios/...` | The `ott_wt_ios` worktree **is** the final_tv worktree: it was switched to branch `final_tv` on 15 Dec at 17:30, after the iOS work was committed (`ac4ce2c`). The name is historical. | None needed. Rename or re-point worktrees if the name is confusing. | Explained |
| 2 | Device time 2 Dec vs server 15 Dec | The emulator boots from a **Quick Boot snapshot saved on 28 Oct** (`fastboot.forceFastBoot=yes`). Each quick boot restores the old guest clock, and network time had not corrected it (`auto_time=1`, user build, no root). | `adb -s emulator-5556 shell cmd network_time_update_service force_refresh` → the emulator is now 0 s off both the Mac and the backend `Date`. To prevent a repeat: after each quick boot run that command, or cold-boot the AVD (Device Manager → Cold Boot Now), or set Quick Boot to "Cold boot". The AVD config was not changed without approval. | Fixed (clock) |
| 3 | `SSLHandshakeException: Chain validation failed`, `CertPathValidatorException: … validity interval is out-of-date`, `ExoPlaybackException: Source error` | **Device clock only.** The CDN `d3vbkzy3heipvb.cloudfront.net` is healthy: certificate `*.cloudfront.net` (Amazon RSA 2048 M04) valid 25 Aug 2026 – 10 Mar 2027; stapled OCSP is **good**, "This Update 15 Dec 00:15 UTC". A device that believes it is 2 Dec sees that OCSP response as not yet valid. | No SSL change (nothing bypassed). After the clock fix the native player starts. | Fixed, verified |
| 4 | `Next signed-access refresh scheduled in 1134984 seconds` (≈ 13.1 days) | `refreshDelay` = server **absolute** expiry − **device** clock. With a 13-day-slow clock, the refresh lands about 13 days late, so the CDN credentials expire mid-session. A fast clock would instead reject valid links as "already expired". Units were correct (seconds and ms both handled). | `SignedPlaybackResponse.fromJson(serverNow:)`: the lifetime is measured in **server time** (expiry − HTTP `Date` of the same response) and expressed on the device clock. Applied to both `/signed-url` and `/completion/signed-url`. The 45 s minimum refresh interval and timer cancellation are unchanged. | Fixed (unit-tested) |
| 5 | `RenderFlex overflowed` in LoginCard (Row 302 px vs 302.8 px) | OTP step, TV card: "Change Number" plus the resend countdown ("Resend OTP in 00:30"). The countdown changes width every second. | Both actions `Flexible`, and labels on one line with ellipsis. Text, focus nodes and look unchanged. | Fixed (not visible on the emulator without sending a real OTP) |
| 6 | 10 Mini-Series catalogue calls (5 languages × Latest + Trending) | The backend takes **one** language per request (`lang` is a single string on `/api/shortsMaster/latest` and `/trending`, on both production and test Swagger), so 2 × N calls are needed. They ran **one after another**, and a repeated load (e.g. Retry during loading) started all 10 again. | Concurrent with a limit of 4 and order preserved (language order, Latest then Trending). An identical load in flight is reused. Failure behaviour unchanged. No combined call (not supported by the backend). | Fixed (unit-tested) |
| 7 | No Playback Preparation request in the logs | Not implemented anywhere (final_ott or final_tv; 0 references). The test server has `POST /anti-piracy/playback/prepare` (not production). Wiring it safely needs a backend change: its 60 s credentials cannot be swapped into an already-created player. See `MINI_SERIES_PREPARATION_API_STATUS_REPORT.md` (final_ott). Poster preloading of the neighbouring episodes is in place. | Not implemented; decision needed (unchanged). | Open |
| 8 | `POST /ott/bookmarks/add` → **409 Conflict** | Toggling uses the local list. When the server already has the bookmark (list not loaded yet, stale card, other device), the app sends add and gets 409. The app then rolled the UI back to "not bookmarked" (wrong) and showed an error. There was also no guard against a second press while syncing. | A 409 on add is verified with the status API (`/bookmarks/status`, `/short-bookmarks/status`): kept as bookmarked **only if the server confirms**, otherwise a real error and rollback. A repeated press of the same item while syncing sends no request. Movies and Mini-Series. | Fixed (unit-tested) |
| 9 | Different device identity at registration vs playback | Registration, login, playback and anti-piracy device registration all use one canonical ID (`DeviceIdentityService`; `getOrCreateDeviceId()` delegates to it). But that service prefers `loggedUser.deviceId`, and **six profile APIs** (`getUserById`, `updateUser`, `updateUserDetails`, `updateUserLocation`, `updateUserLang`, `createUser`) overwrote the saved user with the server's copy. The server's copy carries the device ID of whichever device logged in **last**, so a profile refresh could switch the TV's identity mid-session. | Those six saves keep this installation's saved device ID and update everything else (login, `verifyOTP`, still stores the session's own ID). Device limits and authorization logic unchanged. Logs: no raw device IDs, phone numbers or tokens in code or in the captured log (`SecurityDebugLog` redacts). | Fixed (unit-tested) |
| 10 | TV keyboard and remote | See `FILMYTELL_TV_KEYBOARD_DPAD_FIX_REPORT.md` (digits, Backspace, Numpad Enter, Escape, menu exit, initial focus). Also: the **SMS-permission panel** was caused by SMS OTP autofill (Play services SMS Retriever) on TV, which is now not started on the TV flavor. | | Fixed (earlier today) |

## 2. Measurements (Android TV emulator, same account and episode: Mini-Series 1, part 1)

| Metric | Before (device clock 2 Dec) | After (clock fixed) |
|---|---|---|
| Signed playback URL | 177 ms | 219 ms |
| Native player initialisation | **failed after 3,283 ms** (SSL) | **577 ms** |
| Player fallback to media_kit | 1 of 1 | 0 of 1 |
| Player attached | n/a (fallback) | 805 ms |
| First frame after play | n/a | 104 ms |
| Open → playing | about 3.4 s + fallback | **905 ms** |
| SSL errors in log | 11 | 0 |
| Catalogue requests for 5 languages | 10 sequential (about 10 × RTT) | 10, at most 4 at a time (about 3 × RTT); a duplicate load adds none (test: 10 instead of 20) |

Not measured: Mini-Series detail API time, Playback Preparation time (not implemented), swipe-to-first-frame across several episodes, memory, and physical-device numbers. These need a staging account, so production playback attempts were deliberately not repeated.

## 3. Automated tests and builds

- `dart analyze lib test`: **0 errors**.
- `flutter test`: **913 passed**, 2 skipped (phone/iPhone visual tests not applicable to final_tv), 1 failed (`content_web_fallback_public_detail_test`: web-only screen, google_fonts download answered by the test's HTTP mock; passes on final_ott).
- New tests: `signed_playback_clock_skew_test` (5), `mini_series_catalogue_requests_test`, `bookmark_conflict_test` (3), `device_id_preserved_on_profile_refresh_test`.
- TV profile build installed on the emulator: launches from the TV launcher, login and logged-in Home render, native playback works.

## 4. Emulator / device status

- Emulator: clock fixed and verified; native playback after the fix verified on an episode that was already open in the logged-in session (no purchases, no extra playback started by me).
- **Concurrent use:** during the logged-in checks the emulator was evidently also being used directly: unexpected page changes, and a Razorpay checkout appeared without any OK/Enter from this session. All automated input was stopped, and the checkout was left as found ("Are you sure you want to exit?").
- Home remote navigation on real content (cards, details, focus return) is therefore **not verified**. Repeat it with a test account while nobody else drives the emulator.
- Physical Android / Google TV: NOT TESTED (no device).

## 5. For the backend / CDN team

- CDN and TLS are fine; no action.
- Signed-URL responses: keep sending the standard `Date` header (the app now relies on it to measure link lifetime). Alternatively, add a relative `expiresInSeconds` field.
- `POST /bookmarks/add` 409: please confirm it means "already bookmarked" (and document the body). The app now verifies through the status API either way.
- Consider a multi-language catalogue endpoint (`lang` as a list) if 2 × N calls per open become a load concern.
- Playback Preparation: the credential-lifetime change described in the preparation report.

## 6. Modified files (this task)

`lib/data/models/anti_piracy_models.dart`, `lib/app/core/network/anti_piracy_api_client.dart`, `lib/app/pages/sign in page/LoginCard.dart`, `lib/app/provider/shorts_provider.dart`, `lib/app/provider/bookmarkProvider.dart`, `lib/app/provider/userProvider.dart`, plus the 4 new test files above.
