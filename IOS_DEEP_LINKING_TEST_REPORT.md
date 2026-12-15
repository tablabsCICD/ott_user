# Filmytell iOS – Shared Content Links (Universal Links) Test Report

Branch: `final_iOS` (working tree, not committed) · Date: 2026-12-09 · Simulator: iPhone 18 Pro, iOS 27.0 · Xcode 27.2 · Flutter 3.47.7

## 1. Root cause (confirmed)

**The live `apple-app-site-association` (AASA) file on every Filmytell domain names an app that does not exist.**

| | Value |
|---|---|
| App ID in the live AASA | `6783863260.com.filmytell.ott` |
| App ID iOS needs | `2KXZ4D5XSK.com.filmytell.ott` |

`6783863260` is the **App Store app ID** (from `apps.apple.com/.../id6783863260`), not the Apple **Team ID**. An AASA `appID` must be `<TeamID>.<BundleID>`. The real values come from three sources:
- the Xcode project: `DEVELOPMENT_TEAM = 2KXZ4D5XSK`, `PRODUCT_BUNDLE_IDENTIFIER = com.filmytell.ott`;
- the App Store distribution profile ("iOS Team Store Provisioning Profile: com.filmytell.ott"): `application-identifier = 2KXZ4D5XSK.com.filmytell.ott`;
- the signed archives (1.0.14, 1.0.15): the same application-identifier.

Because no app matches, iOS never associates filmytell.com or filmytell.in with Filmytell. Every shared link therefore opens in Safari, whether or not the app is installed. This happens on every iPhone, every app version, and every sharing app.

**Reproduced:** on the simulator with Filmytell installed, `xcrun simctl openurl booted https://filmytell.com/movie/37` opened Safari on the "Watch on Filmytell / Install Filmytell & Watch" page instead of the app.

The app side (entitlements, native callbacks, Dart parsing) is correct. The fix is **server-side** (section 4). The repository already holds a correct AASA (`web/.well-known/apple-app-site-association`), but production serves a different, hand-written file.

## 2. Evidence

### 2.1 Live AASA and Apple CDN (curl, 2026-12-09)

| URL | HTTP | Content-Type | Redirects | appID |
|---|---|---|---|---|
| https://filmytell.com/.well-known/apple-app-site-association | 200 | *(none sent)* | 0 | `6783863260.com.filmytell.ott` ❌ |
| https://www.filmytell.com/.well-known/… | 200 | *(none)* | 0 | same ❌ |
| https://filmytell.in/.well-known/… | 200 | *(none)* | 0 | same ❌ |
| https://www.filmytell.in/.well-known/… | 200 | *(none)* | 0 | same ❌ |
| https://filmytell.com/apple-app-site-association (root) | 404 | text/html | 0 | – |
| https://app-site-association.cdn-apple.com/a/v1/filmytell.com (and www, .in, www.in) | 200 | application/json | 0 | same ❌ (Apple has cached the wrong file) |

- TLS certificates are valid on all four hosts, with no redirects and no authentication.
- The live file matches every path (`"/": "/*"`), so after correction it must use explicit paths. Otherwise privacy-policy, account-deletion and portal pages would also open the app.

### 2.2 App side (all correct)

| Check | Result |
|---|---|
| `Runner.entitlements` (Release) | `applinks:` filmytell.com, www.filmytell.com, filmytell.in, www.filmytell.in |
| Associated Domains on the App ID | Enabled (the Store profile carries `com.apple.developer.associated-domains = *`) |
| Entitlements in the signed binary | Archives 1.0.14 and 1.0.15 contain all four `applinks:` domains |
| `RunnerDebug.entitlements` | filmytell.com and www, with `?mode=developer` (debug only) |
| Bundle ID / Team ID | `com.filmytell.ott` / `2KXZ4D5XSK` (Debug, Profile and Release are identical) |
| App Store ID | 6783863260 = `com.filmytell.ott`, "FILMYTELL PRIVATE LIMITED", live 1.0.14 (iTunes lookup) |
| Native callbacks | `FlutterSceneDelegate` forwards `scene(_:willConnectTo:)` (cold start), `scene(_:continue:)` (Universal Link, warm or background) and `scene(_:openURLContexts:)` to the vendored `uni_links`, which handles all three |
| Flutter built-in deep linking | `FlutterDeepLinkingEnabled = false`, so there is no conflict with `uni_links` |

### 2.3 Generated share URLs (from the code)

| Content | URL | Notes |
|---|---|---|
| Movie | `https://filmytell.com/movie/{id}` | |
| Short film | `https://filmytell.com/short-film/{id}` | |
| Series | `https://filmytell.com/series/{id}` | |
| Mini series (from cards) | `https://filmytell.com/miniseries/{id}` | Missing from the repo AASA (now added) |
| Mini series (from player) | `https://filmytell.com/short/{id}` | |
| Referral | `https://filmytell.com/register?referralCode=…` | |

- There are no third-party or discontinued link providers.
- The parser also accepts the legacy forms `/ott/…`, `/share/…`, `www.` and `filmytell.in`.
- Real IDs used for testing (public API): movie 37, series 9, short film 34.

### 2.4 final_ott compared with final_iOS

- The same `DeepLinkService` is used on both branches, plus iOS-only changes: referral handling and gifting disabled.
- Android uses App Links (`assetlinks.json`, which is valid and served) and the Play Install Referrer. iOS has no install-referrer equivalent.
- `SceneDelegate.swift` exists only on final_iOS, but it is **not compiled** (it isn't in the Runner Sources build phase). `Info.plist` uses `FlutterSceneDelegate` directly.

## 3. Code changes (app)

| File | Change |
|---|---|
| `lib/app/core/services/DeepLinkService.dart` | 1. **iOS: a content link opens only on top of the main shell.** Before, a logged-in cold start pushed the details page over the splash. The splash then saw `!route.isCurrent` and never moved on, so Back led to a dead splash. The link is now queued until `NavigationPage` mounts (after language, login and OTP when needed).<br>2. A **single-flight guard** on `consumePendingNavigation()`: main, splash and shell all call it at start-up, and a call made meanwhile re-runs after the first, so no link is lost or opened twice.<br>3. **Movie and short film:** `MovieDetailsPage` opens immediately and shows its own loader, the API message with Retry (502/503/504, timeout, offline) and "Content Unavailable". Before, the service fetched first with no loader and dropped the link on any failure.<br>4. **Series and mini series:** a loader during the fetch. A **temporary** failure (5xx, 429, timeout, offline) keeps the link and shows the API message with **Retry / Cancel**; Cancel is the deliberate dismissal. A removed title shows the existing "not available" toast.<br>5. The pending link stores `receivedAt` and is **dropped after 7 days**, so an old link can't reopen on every launch. Entries from older app versions, which have no timestamp, are kept. |
| `lib/app/pages/NavigationPage.dart` | Registers and unregisters itself as the shell (`attachNavigationShell` / `detachNavigationShell`). |
| `web/.well-known/apple-app-site-association`, `web/apple-app-site-association` | Correct appID (unchanged); **added** `/miniseries/*` and `/mini-series/*`, including the `/ott/` forms; **removed** `/gift/*` because gifting is disabled on iOS and those links should stay on the web. These are the files to deploy (section 4). |
| `test/ios_shared_content_link_test.dart` (new) | 21 tests:<br>- share URL round-trip for 5 types × 2 domains;<br>- foreign or invalid links ignored;<br>- the AASA appID equals the Xcode `DEVELOPMENT_TEAM` + bundle ID;<br>- the AASA covers every generated share path and excludes gift, privacy and account-deletion pages;<br>- 7-day expiry;<br>- the splash link is queued;<br>- the logged-out link is kept. |
| `ios/RunnerTests/RunnerTests.swift` | `UniversalLinkSceneTests`: delivers a real `NSUserActivityTypeBrowsingWeb` activity to the live scene delegate and asserts that `uni_links` received it. |

Unchanged: API endpoints, gifting (stays disabled on iOS), referral flow, IAP, bundle ID, signing, version.

## 4. Required server change (not deployed — needs approval)

Deploy `web/.well-known/apple-app-site-association` from this branch to all four hosts:
- `https://filmytell.com/.well-known/apple-app-site-association`
- `https://www.filmytell.com/.well-known/apple-app-site-association`
- `https://filmytell.in/.well-known/apple-app-site-association`
- `https://www.filmytell.in/.well-known/apple-app-site-association`

Requirements:
- HTTPS, HTTP 200, no redirect, no authentication.
- Header `Content-Type: application/json`, which the server currently doesn't send.
- The file name has no `.json` extension.

The essential content:
```json
{ "applinks": { "apps": [], "details": [ {
    "appID": "2KXZ4D5XSK.com.filmytell.ott",
    "paths": [ "/movie/*", "/movies/*", "/series/*", "/miniseries/*", "/mini-series/*", "/short/*", "/shorts/*", "/short-film/*", "/short-films/*", "/register*", "/login*", "/ott/... (same list under /ott)" ],
    "components": [ { "/": "/movie/*" }, "... one entry per path ..." ]
} ] } }
```

After deploying:
1. Confirm with `curl -sI https://filmytell.com/.well-known/apple-app-site-association` (200, application/json).
2. Apple's CDN (`https://app-site-association.cdn-apple.com/a/v1/filmytell.com`) refreshes on its own, typically within 24–48 hours.
3. iPhones pick up the change when the app is installed or updated, and periodically after that. **No new app build is needed for the association itself**, because the shipped 1.0.14 and 1.0.15 binaries already carry the right entitlements.

Recommended website changes (iOS branch of `web/index.html` only; Android unaffected):
1. Add an **"Already installed? Open in Filmytell"** button (`myapp://movie/{id}`) to the iOS content panel. It is the fallback when iOS still opens Safari, for example in in-app browsers or after the customer chose "Open in Safari".
2. Return HTTP 200, not 404, for `/movie/{id}` and the other content pages. The SPA is served as a 404 page today, which can break link previews.
3. Optionally, add `app-argument=https://filmytell.com/movie/{id}` to the Smart App Banner meta tag.
4. The App Store link uses the `/fr/` storefront. iOS redirects to the user's own store, but a region-less `https://apps.apple.com/app/id6783863260` is cleaner.

## 5. Deferred deep linking (not installed → install → first launch)

What exists today:
- The iOS landing page copies the canonical link to the clipboard **only when the customer taps "Install Filmytell & Watch"**.
- On first launch, the app reads the clipboard **once** (`checkDeferredContentInstall`). iOS shows its "Allow Paste" consent prompt.
- If the link is valid, it's stored and opened after language, login and OTP (preserved by the changes in section 3).

Assessment:
- No fingerprinting, no silent tracking, no paid provider.
- The App Store does not pass the URL to the app.
- This mechanism depends on the customer allowing paste. Recovery is therefore **not guaranteed**.
- The reliable fallback once the AASA is fixed: the customer taps the original link again after installing, and it opens the app directly.

Status: **NOT TESTED** end to end. It needs an App Store install on a physical device.

## 6. Test results

| Scenario | Result | Evidence / note |
|---|---|---|
| Reproduce: shared movie link with the app installed | **FAIL (bug reproduced)** | Simulator: Safari landing page instead of the app (section 1) |
| Live AASA validity | **FAIL** | Wrong appID on all 4 hosts and in Apple's CDN |
| Repository AASA (corrected) | PASS | Unit tests: appID = Team ID + bundle ID; covers every share path |
| Universal Link opens the app (iOS routing) | **BLOCKED** | Requires the production AASA deployment (section 4) |
| URL parsing: movie, series, mini series, short, short film; .com and .in; legacy forms | PASS | 21 new tests + existing deep-link suites |
| Invalid, foreign and non-content links ignored | PASS | Unit tests |
| Logged-in cold start: no details page over the splash; opens after the shell | PASS (unit) / NOT TESTED (device) | Widget test: link queued while the splash shows |
| Logged-out: link kept through login and OTP | PASS (unit) | Widget test |
| Stale link (over 7 days) dropped; legacy entry kept | PASS | Unit tests |
| Duplicate link within 1.5 s | PASS (existing logic) | Existing guard plus the new single-flight consume |
| API failure with Retry | PASS (by design, existing page) | `MovieDetailsPage` `ApiErrorView`; series and mini-series Retry dialog (code-reviewed, not device-tested) |
| Native: Universal Link activity reaches `uni_links` | See the Meta report run | `UniversalLinkSceneTests` (section 7) |
| Custom-scheme open on the simulator | NOT TESTED | iOS shows an "Open in Filmytell?" confirmation; no tap automation is available in this headless session |
| Physical iPhone (WhatsApp, Messages, Mail, Notes, Safari) | **NOT TESTED** | No device attached; steps in section 8 |
| Not installed → App Store → install → recover | **NOT TESTED** | Needs a physical device and the App Store build |
| Gifting stays disabled on iOS | PASS | Gift targets ignored on iOS; gift paths removed from the AASA |
| `flutter analyze` | PASS | No new issues. 545 issues = 543 baseline + 2 errors in `integration_test/apple_iap_storekit_test.dart` (its `integration_test` dev dependency is still pending from the IAP task) |
| `flutter test` (full suite) | PASS | **835/835** |

## 7. Native test notes

- `xcodebuild test` previously stalled at "Resolve Package Graph". The cause: Flutter's build script rewrote `FlutterGeneratedPluginSwiftPackage/Package.swift` mid-build (iOS 15.0 → 15.6), which forced a package reload that deadlocked. Running `flutter build ios --simulator --debug` first fixed it.
- With parallel testing on, Xcode runs tests on fresh **cloned** simulators. There, a system "Sign in to Apple Account" prompt blocked the test host. No credentials were entered.
- Re-run without clones: `xcodebuild test … -parallel-testing-enabled NO -only-testing:RunnerTests/UniversalLinkSceneTests`.

## 8. Physical iPhone steps (after the AASA deployment)

1. Wait until `https://app-site-association.cdn-apple.com/a/v1/filmytell.com` shows `2KXZ4D5XSK.com.filmytell.ott`.
2. Delete and reinstall Filmytell, or update it. iOS fetches the association at install.
   - First check that there are no unresolved wallet payments.
   - Get approval before deleting the app.
3. Send `https://filmytell.com/movie/37` to yourself through WhatsApp, Messages, Mail and Notes, and tap it in each. Filmytell should open on that movie, both logged in and logged out (after OTP).
4. In Safari, typing the URL in the address bar stays in Safari; that is normal iOS behavior. Long-press the link and choose "Open in Filmytell".
5. Repeat with `/series/9`, `/short-film/34` and a mini-series link, with the app closed, in the background and in the foreground.
6. Not installed: tap the link, choose Install, install, open the app, allow paste when asked, then log in. The movie should open. Also tap the original link again after installing.

## 9. Remaining blockers

- Production AASA deployment (website administrator; approval required).
- Physical-device and App Store install testing.
