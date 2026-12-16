# Filmytell: final_ott → final_tv Synchronization Report

Date: 15 Dec 2026. Destination: branch `final_tv`, worktree `ott_wt_ios`. Source: `final_ott` at `8e9c70f` (unchanged).
No git merge, no new branch or worktree, nothing committed, pushed or uploaded.

## 1. Setup and method

- **Worktree:** `ott_wt_ios` is on branch `final_tv` (switched there by the user at 17:30, after committing the iOS work as `ac4ce2c` on `final_iOS`). A second worktree, `ott_wt_tv`, sits on the same commit in detached HEAD with uncommitted TV payment work from 7 Dec.
  - Per the user's choice, that 7 Dec work was copied into `ott_wt_ios` as an exact patch (byte-identical, verified).
  - `ott_wt_tv` was left untouched as a backup.
- **Divergence:**
  - Merge base `3e081a9` (5 Oct). final_ott has 38 commits since then (about +87k lines in `lib/`); final_tv has 22 commits (+24k).
  - 170 files changed only in final_ott, 77 in both, 39 only in final_tv.
- **Method:** a 3-way reconciliation per file (base / final_tv / final_ott), never a branch merge.
  1. Files TV never changed take final_ott's version (141).
  2. Clean 3-way merges are applied as-is (9).
  3. Every remaining file is reconciled hunk by hunk:
     - logic files by hand;
     - 49 UI files (~280 hunks) by 4 parallel agents, then reviewed, tested and fixed here.
  - Rule for UI files: keep every TV focus/DPAD construct and TV layout, and port final_ott's behaviour, APIs, states and localization into it.
- **Line endings:** 49 TV files used CRLF and were normalised to LF.
- **The 7 Dec TV payment work:** this was a TV adaptation of final_ott's own payment work (`d90de1c` and earlier). final_ott's newer, released implementation was taken.
  - The 7 Dec files are backed up in scratch and kept in `ott_wt_tv`.
  - The TV-specific payment behaviour was verified by TV's own test `payment_page_tv_test` against the final_ott implementation: TV never auto-starts a payment, two Select presses create one order, Back is blocked while confirming.

## 2. Feature comparison

DPAD column: "kept" means the TV focus/remote code was preserved and the feature is reachable by remote.
Testing column: unit = automated tests; emu = verified on the Android TV emulator; n/t = not tested (needs a test account, content or a device).

| Feature | final_ott | Previous final_tv | Updated final_tv | DPAD | Testing |
|---|---|---|---|---|---|
| Public catalogue: Content Detail / Latest / Top Ten (`public_catalogue_service`, `public_content_detail` model) | Yes | No | Yes | n/a (data) | unit |
| Ratings & reviews: paged API, review privacy, review list card | Yes | Partial | Yes | kept | unit |
| Centralised API errors (`ApiFailure`, `ApiErrorView` + Retry) | Yes | No | Yes, on TV pages too | Retry focusable | unit, emu (Search, Wallet) |
| Wallet: Completed / In Progress tabs, pending-recharge recovery, payment status dialog | Yes | 7 Dec partial | Yes | TV layout kept, focusable tabs | unit, emu (guest view) |
| Razorpay wallet recharge (order idempotency, verification, GET fallback) | Yes | 7 Dec variant | final_ott implementation | Open Checkout autofocus, double-Select guard | unit (TV test passes) |
| Coupons / discounts (movie, series) | Yes | No | Yes | coupon field leaves on Up/Down (fixed) | unit |
| Purchase confirmation, invoice dialog, purchase history | Yes | Partial | Yes | Done autofocus (fixed); TV history grid kept | unit |
| Mini-Series commerce (full purchase, gift) | Yes (flag on) | No | Yes (`ENABLE_MINI_SERIES_COMMERCE` default on) | sheets reachable | unit |
| Mini-Series player (superseded loads, background release, poster preload, error + retry) | Yes | Older | Yes | TV episode keys kept (Up/Down episodes, OK play/pause, Left/Right seek) | unit |
| Playback completion tracking, 75% view rule, signed URL / attempts | Yes | Partial | Yes (see §5.1) | player keys kept | unit |
| Continue Watching (series enrichment, episode poster) | Yes | Yes | Yes. TV keeps its remote row; final_ott's swipe banner is phone-only | kept | unit |
| Gifting / gift deep links / "Gifted to you" | Yes | Yes | Yes (gifting is not disabled on TV) | gift dialog focus added | unit |
| Localization (1,119 keys, 14 languages) | Yes | 254 keys | Yes | n/a | generated |
| Login / OTP / referral / gift codes | Yes | TV keypad | Both: TV keypad + final_ott logic | keyboard fixed (separate report) | unit, emu |
| Home (rows, states, gifted row, Top Ten) | Yes | TV home | TV layout + final_ott data/states | kept | unit; rows n/t |
| Search (states, filter) | Yes | TV search | TV grid + final_ott states | kept | emu |
| Movie / series details | Yes | TV | TV layout + final_ott fixes (release dates, cast/gallery gating) | kept | unit |
| Orientation handling (`AppOrientation`) | Yes | own | final_ott + TV guard (never portrait on TV) | n/a | unit |
| Backend environment (`FILMYTELL_API_ENV`) | Yes | No | Yes. TV defaults to production; test server only in debug/profile with the define | n/a | unit, release scan |
| Web landing / SEO pages | Yes | n/a | final_ott versions (web only) | n/a | n/a |
| Phone-only redesigns (glass app bar, swipe banner) | Yes | n/a | Not used on TV (deliberate) | n/a | 2 tests skipped with reason |

Totals: 150 tracked files changed and 102 new files (39 `lib/`, 63 tests). Excluded as mobile-only on TV: the swipe-only Continue Watching banner, the phone glass app bar, and final_ott's update dialog (TV had removed its callers).

## 3. Fixes made during integration (beyond the merge)

| Area | Problem found | Fix |
|---|---|---|
| Orientation | final_ott's `AppOrientation` treats a 960×540-logical TV as a phone and would request portrait in players | TV flavor never requests portrait; it re-applies landscape when a player closes (test `android_tv_orientation_restore_test` rewritten as a behavioural test) |
| Dashboard | TV's "clear rows at load start" broke final_ott's "keep rows when a same-type reload fails" | Clear only when the content type changes; removed a duplicated stale-response guard |
| Series details | The non-TV episode card overflowed by 15 px (TV rail height 300 vs final_ott 320) | Non-TV 320, TV 230 |
| Wallet | final_ott `WalletProvider` had no `clear()` but TV logout needs it (shared TVs) | Added `clear()` with final_ott's state fields |
| Login (phone layout) | TV had dropped form validation; the phone showed a toast instead of the inline error; the cursor blink ran on phones | Validation restored off TV; blink only on the TV keypad layout |
| Downloads | Unawaited retry inside `try` (also in final_ott) | `return await` |
| `api_constant.dart` | Test-server switch | Production by default on TV; `test` only in non-release builds |

Keyboard / remote fixes are in `FILMYTELL_TV_KEYBOARD_DPAD_FIX_REPORT.md`.

## 4. Verification

| Check | Result |
|---|---|
| `dart analyze lib test` | **0 errors** (681 info/warnings; was 1,117 errors mid-merge) |
| `flutter test` | **903 passed, 2 skipped, 1 failed** |
| TV release APK `flutter build apk --release -t lib/main_tv.dart --flavor tv --dart-define=FLAVOR=tv` | PASS. `build/app/outputs/flutter-apk/app-tv-release.apk` (124.7 MB) |
| TV release App Bundle | PASS. `build/app/outputs/bundle/tvRelease/app-tv-release.aab` (100.0 MB) |
| Release backend URL | PASS. Test host 0 times, production 30 times in compiled Dart (arm64, armv7, x86_64) |
| Release manifest | `com.filmytell.ott` 1.0.3 (67) unchanged; `leanback-launchable-activity`; `android.software.leanback` required; touchscreen **not required** |
| TV emulator (Android TV API 34) | Launch from the TV launcher, login keypad, guest Home, menu, Profile, Wallet, Search, Back/Escape, dialogs: PASS (see keyboard report) |
| Physical Android / Google TV | NOT TESTED (no device) |
| Logged-in flows (Home rows, details, playback, purchases, wallet recharge) | NOT TESTED (needs a test account) |

Test changes:
- Several final_ott UI tests now run at a phone size, because final_tv treats any landscape window ≥ 800 px as TV.
- Some final_ott tests were aligned with the newer payment API.
- Two phone/iPhone visual tests are skipped on final_tv, with the reason recorded in the test.
- The remaining failure, `content_web_fallback_public_detail_test` ("one public detail call"), is a test-harness timing issue on a web-only screen. A google_fonts download is answered by the test's HTTP mock (checksum error). It passes on final_ott and does not affect the TV app.

## 5. Decisions for you

1. **TV playback still bypasses signed playback.** TV's existing "TEMPORARY TV DIAGNOSTIC BYPASS" in `playMoviePage` plays the raw video URL: no signed URL, no attempt limit, no completion counting. It was kept because removing it changes TV playback. Removing the single `if (FlavorConfig.current.isTv) {…}` block enables final_ott's secure flow. This needs a test on real TV hardware.
2. **Mini-Series commerce and gifting are enabled on TV** (final_ott defaults; TV had no gift hiding). Confirm this is intended for the TV store build.
3. **Version:** `pubspec.yaml` 1.0.3+67 (used by the APK) vs `app_constant.dart` build 79 (your uncommitted bump).
4. On Android, offline downloads now play through the native player (final_ott routing) instead of media_kit. Test on a device.
5. **Guest Home is empty** on TV (before and after; Home loads nothing without a user). Recommend public rows or a sign-in panel.
6. A few TV-only strings have no translation keys (e.g. "STEP 1 OF 2", "Skip & Browse App as Guest", "Checkout", "Order summary").

## 6. Pending

- Logged-in remote testing on the emulator and a physical TV (test account / staging).
- The web-only test-harness failure above.
- The `ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved` deletion was already present when the worktree was switched to final_tv (an iOS leftover). Left untouched.
