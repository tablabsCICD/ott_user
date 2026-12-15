# Filmytell OTT – final_ott → final_iOS Synchronization Report

**Date:** 15 December 2026
**Source:** `final_ott` @ `2e7765b` (unchanged)
**Destination:** `final_iOS` worktree `/Users/swatinavale/workspace/OTT/ott_wt_ios` (HEAD `d949dcf`, pubspec `1.0.15+2`), working tree only – **nothing committed, pushed, merged or uploaded**
**Merge base:** `a4a9cc8` (6 Nov 2026)
**Audience:** iOS/Flutter developers, project manager

## 1. Summary

| Item | Result |
|---|---|
| final_ott commits analysed | 25 (6 Nov – 15 Dec 2026) |
| Files analysed (lib, test, assets, pubspec) | 189 |
| Already identical on final_iOS | 67 files (coupons, invoice, purchase history, API error handling, wallet provider, secure playback controller, completion tracker, Mini-Series provider incl. view/like authorization, etc.) |
| Shared files changed on both branches | Only 22 had final_ott changes the iOS copy did not yet contain; all other shared files already carried the latest final_ott logic, differing only by iOS-specific code |
| Newly integrated | 7 of those 22 files merged, plus 6 new files (13 in total); the other 15 were excluded (Android Razorpay payments, gifting, or Android-only/no-op deltas in `main.dart`, `SeriesBillingPage.dart`, `widget_test.dart`) |
| Excluded (Android-only / disabled on iOS / size work / web) | Razorpay, gifting, size, web/SEO and Android platform changes (section 6), including all asset and pubspec changes |
| Git conflicts | 0 remaining (3-way merges from the closest final_ott ancestor; `api_constant.dart` merged by hand) |
| Dependency changes | None |
| Flutter tests | Before: 835 passed. After: **871 passed, 0 failed** |
| Analyzer | 0 errors (540 infos/warnings; changed files carry only the warnings already present in final_ott) |
| iOS release build | **Succeeded** – `flutter build ios --release --dart-define=ENABLE_MINI_SERIES_COMMERCE=true`, automatic signing, team `2KXZ4D5XSK`, `Runner.app` 72.7 MB. Not archived, not uploaded |
| Simulator / physical iPhone | **Not tested** (no booted simulator, no device, no test account) |
| Apple IAP, gifting, iOS configuration | Unchanged (verified file by file, section 5) |

**Important:** final_ott does **not** contain a Playback Preparation (`/anti-piracy/playback/prepare`) or v2 episodes (`/api/v2/mini-series/{id}/episodes`) integration, so neither could be transferred. Both APIs exist on the test server; see `ott_user/FILMYTELL_MINI_SERIES_PLAYBACK_VERIFICATION_REPORT.md` for the contract and the design decision that is still required.

## 2. Method

1. Backed up the iOS working tree before any change: tracked diff, untracked files (tar) and a stash object `367aa977…` created with `git stash create` (working tree and refs untouched). Location: `scratchpad/ios_backup_20261215`.
2. Ran the iOS test suite as a baseline (835 passed).
3. For every file final_ott changed since the merge base, compared final_ott, the merge base and the iOS working tree (including its 95 uncommitted changes). For files changed on both sides, the **closest final_ott ancestor** of the iOS copy was used as the 3-way merge base, so only final_ott changes the iOS copy did not yet have were applied (e.g. `ShortsPlayerPage.dart`: iOS = final_ott `a4c13d9` + 20 iOS-specific lines).
4. Excluded Android-only, gifting and size-optimisation changes (section 6).
5. Applied the remaining changes, then analyser, tests and a signed release build.
6. The build's `pod install` reformatted three cosmetic lines of `project.pbxproj`; the file was restored to its exact pre-merge content.

## 3. Feature comparison

| Sr. No. | Feature | final_ott Status | Previous final_iOS Status | Updated final_iOS Status | Testing Status |
|---|---|---|---|---|---|
| 1 | Mini-Series first performance pass (non-blocking view/detail, single view per episode, wallet balance once per page, watermark off the critical path) | Done (`9d2f1e0`) | Already integrated | Unchanged | Automated tests pass |
| 2 | View-count and like/unlike authorization fix, single-flight likes | Done | Already integrated (identical `shorts_provider.dart`) | Unchanged | Automated tests pass |
| 3 | Background series-detail refresh 4 s after a view | Done (`baadeec`) | Missing | **Integrated** | Automated test; device pending |
| 4 | Background disposal of the previous player (never two decoders) | Done | Missing | **Integrated** | Device pending |
| 5 | Pause both players before release (no overlapping audio) | Done | Partly (sequential pause) | **Integrated** | Device pending |
| 6 | Neighbour episode poster precaching + episode poster placeholder | Done | Missing | **Integrated** | Automated test; device pending |
| 7 | Rapid swipe handling (load generation, queued index) | Done | Already integrated | Unchanged | Automated tests pass |
| 8 | Mini-Series gift button / sheet | Present | Removed on iOS | **Still removed** | Verified in merged source |
| 9 | Playback Preparation API / next-episode preparation | **Not implemented** | Not implemented | Not implemented | Not applicable |
| 10 | v2 Mini-Series episodes API | **Not implemented** | Not implemented | Not implemented | Not applicable |
| 11 | Public Content Detail service and model (type+id cache, LRU, stale-while-revalidate, bounded retry) | Done | Missing | **Integrated** | Automated tests pass |
| 12 | Anonymous public catalogue calls (`ApiHelper.getPublicApi`) | Done | Missing | **Integrated** | Automated tests pass |
| 13 | Latest: documented `MINI_SERIES` filter, `contentId` alias, `hasNext` paging, empty-page state | Done | Missing | **Integrated** | Automated tests pass |
| 14 | Cast as objects, numeric `rentlDuration` (`content.dart`) | Done | Missing | **Integrated** | Automated tests pass |
| 15 | Shared-link fallback page using Detail; Mini-Series never falls back to movie lookups | Done | Missing | **Integrated** | Automated widget tests pass |
| 16 | `ENABLE_PUBLIC_CONTENT_DETAIL` build switch | Done | Missing | **Integrated** (default on) | Automated test |
| 17 | Public reviews without `userId` | Model tolerant | Model tolerant (identical) | Unchanged | Automated test |
| 18 | Coupons and discounts | Done | Already integrated (identical services/widgets) | Unchanged | Automated tests pass |
| 19 | Mini-Series full purchase | Done | Already integrated | Unchanged | Automated tests pass |
| 20 | Invoice dialog, purchase history | Done | Already integrated (identical) | Unchanged | Automated tests pass |
| 21 | Centralized API error handling, loading/error states | Done | Already integrated (identical) | Unchanged | Automated tests pass |
| 22 | Wallet balance loading states | Done | Already integrated | Unchanged | Automated tests pass |
| 23 | Secure playback, playback attempts, 75% movie view, watermark | Done | Already integrated (identical controller/trackers) | Unchanged | Automated tests pass |
| 24 | `PLAYBACK_COMPLETION_COUNTING` | Off by default | Off by default | Off (not enabled) | — |
| 25 | `ENABLE_MINI_SERIES_COMMERCE` | On | On | On | — |
| 26 | Razorpay wallet recharge, verification, recovery, payment-status dialogs, pending recharge | Done (Android/Web) | Not used (Apple IAP) | **Excluded** | — |
| 27 | Gift purchase, gift history/details error states, gift claim dialog, Mini-Series gift codes | Done | Hidden on iOS | **Excluded – still hidden** | — |
| 28 | APK/AAB size work (assets removed/recompressed, unused packages, Gradle font exclusion, notification plugin pin) | Done | — | **Excluded** | — |
| 29 | Web SEO generator, Meta tag, web deployment files | Done | — | **Excluded** | — |

## 4. Modified files (final_iOS working tree)

Modified:
- `lib/app/pages/shorts page/component/ShortsPlayerPage.dart` (+107/−9 vs. pre-merge; iOS gift removal kept)
- `lib/data/models/content.dart`
- `lib/app/core/network/api_helper.dart` (adds `getPublicApi`)
- `lib/app/core/constant/feature_flags.dart` (adds `ENABLE_PUBLIC_CONTENT_DETAIL`)
- `lib/app/core/constant/api_constant.dart` (adds `publicContentDetail`, `MINI_SERIES` normalisation; base URL unchanged = production)
- `lib/presentation/web_landing/models/web_landing_provider.dart`
- `lib/presentation/web_landing/screens/content_web_fallback_screen.dart`

New:
- `lib/app/core/services/public_catalogue_service.dart`
- `lib/data/models/public_content_detail.dart`
- `test/public_catalogue_api_test.dart`, `test/content_web_fallback_public_detail_test.dart`, `test/web_public_content_lookup_test.dart`, `test/mini_series_playback_prep_test.dart`

Totals vs. the pre-merge snapshot: 7 files, +451/−59 lines, plus 6 new files. The 95 pre-existing uncommitted changes are preserved (merged, not overwritten).

Note: on the native iOS app the web-landing and fallback-screen code runs only in web builds of ≥ 1024 px (`SplashScreen`); the website is built from final_ott. These files were synchronised for parity and test coverage; the `content.dart` parsing changes apply to the native app.

## 5. Preserved iOS-specific implementations (verified unchanged against the pre-merge snapshot)

- Apple In-App Purchase: `AppleIapService.dart`, `AppleWalletRechargeScreen.dart`, StoreKit configuration (`FilmytellTesting.storekit`, StoreKit test scheme) – untouched.
- Gifting switch `lib/app/core/services/wallet_platform.dart` (`isGiftingHidden`) – untouched; merged Mini-Series player still has no gift button.
- `ios/Runner/Info.plist`, `AppDelegate.swift`, `SceneDelegate.swift`, `Runner.entitlements` (Associated Domains), `ios/Podfile`, `ios/Runner.xcodeproj/project.pbxproj` (bundle id, team, signing, deployment target), URL schemes, Facebook/Meta configuration – untouched.
- `pubspec.yaml` / `pubspec.lock` – untouched (no dependency changes).
- No Stripe code exists or was added.

## 6. Excluded changes and reasons

| Group | Files (examples) | Reason |
|---|---|---|
| Android Razorpay payments | `PaymentPage.dart`, `PaymentService.dart`, `razorpay_*`, `payment_result.dart`, `pending_recharge_section.dart`, `payment_status_dialog.dart` deltas, Razorpay recovery in `NavigationPage.dart`, Razorpay parts of `api_constant.dart`, `SeriesBillingPage`/`MovieBillingPage` Razorpay branches, related tests | iOS uses Apple IAP; Razorpay paths are unreachable on iOS |
| Gifting | `giftProvider.dart`, `GiftedMoviesPage.dart`, `GiftDetailsPage.dart`, `gift_claim_dialog.dart`, `mini_series_gifts_page.dart`, MSG- codes in `gift_deep_link_service.dart`, `gifted_content_info_test.dart` | Gifting stays disabled on iOS; these screens are behind `isGiftingHidden` |
| Size optimisation | 8 deleted + 7 recompressed images, removal of 5 packages, Gradle Lucide font exclusion, `flutter_local_notifications ^22.3.3` pin | Explicitly out of scope; Android build fixes |
| Web/SEO | `tool/seo_prerender.py`, `web/index.html`, `.well-known` | Not part of the native app |
| Android platform | Gradle, AndroidManifest, R8/ProGuard, FLAG_SECURE, Install Referrer, TV | Android-only |
| Localisation | `.arb` / generated `app_localizations*` | No new strings required by the integrated code (analyser clean) |

## 7. Testing

| Check | Result |
|---|---|
| `flutter test` (before) | 835 passed |
| `flutter test` (after) | **871 passed, 0 failed** (+36 new: public catalogue, fallback screen, web lookup, Mini-Series preparation helpers) |
| `flutter analyze lib test` | 0 errors; no new warnings in changed files |
| `flutter build ios --release --dart-define=ENABLE_MINI_SERIES_COMMERCE=true` | Succeeded, signed (automatic, team `2KXZ4D5XSK`), 72.7 MB `.app` |
| iOS simulator | Not run (no booted simulator) |
| Physical iPhone | Not run (no device connected) |
| Apple IAP sandbox / StoreKit local test | Not run (requires device/simulator session) |
| Mini-Series swipe-to-first-frame, endurance (20–30 min) | Not measured |
| Test-server playback verification | Blocked: no test account; app base URL is production |

## 8. Pending issues

1. Playback Preparation and v2 episodes integration – not in final_ott; needs a design decision (prepare credentials expire in 60 s while the native player's headers are fixed) and a test-server account.
2. iOS screen-recording protection is still a no-op (`AppDelegate.setScreenCaptureProtection`); the Android FLAG_SECURE change was not transferable. An iOS implementation (`UIScreen.isCaptured` handling) is recommended for the movie and Mini-Series players.
3. Simulator, physical-device, IAP sandbox, Universal Link and Mini-Series performance tests on iOS.
4. Locked Mini-Series episodes are purchased on swipe without confirmation or idempotency key (existing behaviour on both branches).
5. Commit of the iOS working tree (now 95 + 13 changed files) after review.

No commit, push, archive or App Store Connect upload was made.
