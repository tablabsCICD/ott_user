# Filmytell – Jio Store Compliance Report

| Item | Value |
|---|---|
| Date | 2 Dec 2026 |
| Branch | `final_jio_store` @ `ad811e5` (plus uncommitted version edits in `pubspec.yaml` / `app_constant.dart`) |
| APK | `build/app/outputs/flutter-apk/app-jio-release.apk` |
| Build command | `flutter build apk --release --flavor jio -t lib/main_jio.dart` |
| SHA-256 | `d289e24f1817a936e3addb5453a3c2c6b8efef8fb2f0881aec1eaccda1746c56` |
| Package / version | `com.filmytell.ott` · versionName `1.0.0` · versionCode `1` |
| SDK | minSdk 24 · targetSdk 34 · compileSdk 36 |
| ABIs | `arm64-v8a`, `armeabi-v7a` |
| Signing | APK Signature Scheme v2, valid; signer `CN=Swati Navale, OU=Tablabs, O=Tablabs Technologies Pvt Ltd`, cert SHA-256 `7a0a0aac…254b9` |
| Test device | Android TV emulator `Jio_STB_TV_Emulator` (Android 14 / API 34, arm64-v8a, 4 vCPU, 2 GB RAM, 1920×1080 @ 320 dpi) |

**Scope of evidence.** All dynamic results below come from the **emulator**. No physical Jio STB was available, so hardware-specific behaviour (decoder, GMS availability, boot time, real remote) is unverified. No application source code was changed for this audit, and no real-money transaction was made.

---

## Summary metrics

| Metric | Value (emulator) |
|---|---|
| Release APK size | 81,588,085 bytes = **77.81 MiB** (81.6 MB) |
| Installed code footprint | **77.8 MiB** (`du` of `/data/app/…/com.filmytell.ott-*`, 79,704 KiB; `oat/` not readable without root) |
| App data size | Not measured (needs root, or `dumpsys diskstats` per-app sizes, which were empty) |
| RAM (PSS) | **avg 150.9 MB, peak 229.3 MB** (292 samples, 2 s interval) |
| CPU (% of all 4 cores) | **avg 2.2 %, peak 29 %** (peak ≈ 116 % of one core) |
| Response time | Cold start to first frame **179–260 ms**; splash to login **2.0 s** (3/3 runs); warm (hot) start **36 ms**; OTP to home **< 5 s** |
| Minimum Android SDK | **24 (Android 7.0)** |
| NDK | **r25c** (libmpv, libdatastore_shared_counter), **r26b** (libmediakitandroidhelper), **r28c** (libflutter) |
| GMS dependency | Client libraries **bundled** (18 GMS/Firebase artifacts); Firebase **not initialized** on the Jio flavor |
| ProGuard / R8 | **Enabled** (`isMinifyEnabled = true`, `isShrinkResources = true`; `mapping.txt` 296,631 lines) |
| App crashes / ANRs | **0 / 0** observed in today's emulator sessions |
| Emulator crashes | **1** – the emulator process exited during movie playback with a host GPU error (`Failed to restore previous context: 12297`); the app logged no exception before it |
| Stability test | **0 h** – 24 h Monkey prepared, not started (see Q5) |
| Questions | **11 PASS · 8 FAIL · 7 PENDING · 2 INFO** (28 total) |
| Submission readiness | **NOT READY** (see final section) |

### CPU and memory by phase (emulator, release APK)

| Phase | Samples | CPU avg % | CPU peak % | PSS avg MB | PSS peak MB |
|---|---|---|---|---|---|
| Cold start ×3 + warm start | 21 | 1.7 | 7.0 | 91.7 | 93.4 |
| Login (D-pad keypad, OTP) | 21 | 3.0 | 10.0 | 101.9 | 150.1 |
| Home loaded | 5 | 0.6 | 2.0 | 131.9 | 142.5 |
| Home scrolling (D-pad) | 14 | 0.9 | 3.0 | 125.9 | 129.0 |
| Home idle | 90 | 1.0 | 23.0 | 128.8 | 175.3 |
| Trailer playback (60 s, full screen) | 47 | 3.3 | 20.0 | 212.6 | 219.8 |
| Details page idle (inline trailer) | 28 | 2.9 | 29.0 | 162.5 | 229.3 |
| Movie playback (≈ 90 s, rented title) | 66 | 3.0 | 7.0 | 173.5 | 175.5 |
| **All** | **292** | **2.2** | **29.0** | **150.9** | **229.3** |

CPU is from `top -b -n 1 -p <pid>`, divided by 4 cores. PSS is `dumpsys meminfo <pid>` TOTAL PSS. The emulator's video decoding is software/host-assisted, so the playback figures are **not** representative of STB hardware decoding.

---

## Questions 1–28

### Q1. Foreground CPU utilization below 50%?
- **Answer: Yes (emulator)** · **Status: PASS**
- **Measured:** average 2.2 %, peak 29 % of total CPU across login, home navigation, scrolling and trailer/movie playback (table above).
- **Evidence:** `top` samples every 2 s.
- **Limitation:** emulator only; repeat on a physical STB.

### Q2. Application responsiveness below 5 seconds?
- **Answer: Yes (emulator)** · **Status: PASS**
- **Measured:**
  - Cold start first frame: 260 / 179 / 209 ms (`am start -W`).
  - Splash to login screen: 2.0 s ×3 (`SPLASH_TRACE` timestamps).
  - Hot start: 36 ms. Cold start after upgrade: 986 ms.
  - OTP verify to home content: under 5 s.
- **Code:** the splash has a 4 s safety timer, and storage/token reads have 1 s timeouts (`SplashScreen.dart`, `app_bootstrap.dart:67-79`), so startup cannot hang indefinitely.
- **Slow network:** with the emulator throttled to GSM/EDGE, the home screen showed skeleton loaders and filled in once the speed was restored. Content API latency on slow links was not timed precisely.

### Q3. Permissions in the merged release manifest – unnecessary or sensitive?
- **Answer: No unnecessary or sensitive permissions** · **Status: PASS**
- **Permissions:** `INTERNET`, `ACCESS_NETWORK_STATE`, `WAKE_LOCK` (video playback), and `com.filmytell.ott.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` (AndroidX internal, app-private signature permission).
- **Evidence:** `aapt2 dump permissions` on the APK; merged manifest `build/app/intermediates/merged_manifest/jioRelease/processJioReleaseMainManifest/AndroidManifest.xml:43,64,65,140`.
- **Hardware features:** camera, microphone, location/GPS, telephony, NFC, Bluetooth, touchscreen and USB host are all declared `required="false"`. Required: `android.software.leanback` and `android.hardware.screen.landscape`.

### Q4. Encryption of sensitive information at rest and in transit?
- **Answer: No** · **Status: FAIL**
- **In transit:**
  - The production API is HTTPS (`ApiConstant.baseUrl = https://filmytell.com/ott/`).
  - But cleartext HTTP is permitted app-wide: `usesCleartextTraffic="true"` (merged manifest `:151`) and `res/xml/network_security_config.xml` (`<base-config cleartextTrafficPermitted="true" />` plus an EC2 domain).
- **At rest:**
  - The auth token and user profile are stored in **plain `SharedPreferences`**: `lib/app/core/utils/sharepreferences.dart:81` (`setAuthToken`) and `:45` (`currentUser` JSON).
  - Only the device ID uses `FlutterSecureStorage` (`lib/app/core/services/device_identity_service.dart:20-30`).
  - `android:allowBackup` is not set, so Android's default (backup allowed) applies.
- **Payment data:** card and UPI details are handled inside the Razorpay checkout (outside the app), and the app does not store them.
- **Recommended fix:** move the token to `FlutterSecureStorage`; restrict cleartext to `false` (keeping only domains that truly need HTTP); set `android:allowBackup="false"`. Estimate: 1–2 days plus regression.

### Q5. 24-hour stability test without crashes/ANRs?
- **Answer: Not Verified** · **Status: PENDING**
- **Status:** no 24-hour test record exists, and none was run.
- **Reason it was not started unattended:**
  - Monkey sends random keys. On the login screen these type random 10-digit numbers and press "Send OTP", which would send real SMS to third parties.
  - Left logged in, it could spend wallet balance on purchases.
  - Network access cannot be disabled on this emulator image without root.
- **Prepared command** (run only on an isolated or test backend, or with the network blocked):
  `adb -s <serial> shell "nohup monkey -p com.filmytell.ott --throttle 500 --pct-syskeys 0 --ignore-timeouts --monitor-native-crashes -v -v 172800 > /sdcard/monkey_24h.log 2>&1 &"`
  Then collect `/sdcard/monkey_24h.log` and `adb logcat -b crash`.
- **Observed so far:** 0 app crashes or ANRs over about 3 hours of manual and scripted use today.

### Q6. GMS / Firebase / Play Services dependencies – mandatory?
- **Answer: Bundled; not required for startup; GMS-free operation Not Verified** · **Status: PENDING**
- **Bundled artifacts:**

  | Library | Version |
  |---|---|
  | play-services-auth | 21.2.0 |
  | play-services-auth-base | 18.0.10 |
  | play-services-auth-api-phone | 18.0.2 |
  | play-services-base | 18.3.0 |
  | play-services-basement | 18.8.0 |
  | play-services-cloud-messaging | 17.2.0 |
  | play-services-fido | 20.0.1 |
  | play-services-identity | 17.0.0 |
  | play-services-location | 21.2.0 |
  | play-services-maps | 17.0.0 |
  | play-services-stats | 17.0.2 |
  | play-services-tasks | 18.4.0 |
  | play-services-wallet | 18.1.3 |
  | firebase-iid-interop | 17.1.0 |
  | firebase-measurement-connector | 19.0.0 |
  | firebase-encoders, -json, -proto | 17.0.0 / 18.0.0 / 16.0.0 |

  They come from `firebase_messaging`, `firebase_core`, `geolocator`, `sms_autofill` and `razorpay_flutter` (`pubspec.yaml:46,53,57,58,60`).
- **Runtime:**
  - The Jio flavor skips Firebase and push initialization: `lib/app/flavor/app_bootstrap.dart:162`, `:250`, `:328` (`!FlavorConfig.current.isJio`).
  - On the emulator, Razorpay checkout showed an "Enable Google Play services" dialog. After dismissing it, the UPI QR option remained usable (no payment made).
  - `google_fonts` fetches fonts from `fonts.gstatic.com` at runtime and falls back to built-in fonts when this fails.
- **Limitation:** the emulator image includes GMS, so behaviour on a GMS-free Jio STB is unverified.

### Q7. Android M (API 23) compatibility?
- **Answer: No** · **Status: FAIL**
- **Evidence:** `minSdkVersion 24` (merged manifest `:7-9`; `android/app/build.gradle.kts:55` uses `flutter.minSdkVersion`). The APK cannot be installed on API 23.
- **Resolution:** API 23 support would need `minSdk = 23`, plus verification that every plugin (media_kit, video_player, Razorpay, Firebase) still supports it. Not recommended without confirming that Jio requires it.

### Q8. Native Android Leanback framework or custom Flutter TV UI?
- **Answer: Custom Flutter TV UI with Leanback launcher integration** · **Status: INFO**
- **Evidence:**
  - Declares `android.software.leanback` (required), `LEANBACK_LAUNCHER` (merged manifest `:176`) and `android:banner`.
  - The UI is entirely Flutter (`lib/app/widgets/ott_tv_app_shell.dart`, `ott_tv_focus.dart`). The `androidx.leanback` library is not included in the APK.

### Q9. Local and global voice search?
- **Answer: No** · **Status: FAIL**
- **Evidence:** no `speech_to_text`, `RecognizerIntent`, `android.intent.action.SEARCH` or searchable configuration in `lib/`, `android/` or `pubspec.yaml`. Search is text-only (`lib/app/pages/search page/SearchPage.dart`).
- **Resolution, if Jio requires it:** add the Android searchable/`SEARCH` intent for global search, plus in-app voice input. Estimate: 3–5 days.

### Q10. Native libraries – ABIs, NDK, toolchain, compliance?
- **Answer: arm64-v8a and armeabi-v7a; NDK r25c / r26b / r28c** · **Status: PENDING** (Jio's required NDK version was not provided)

| Library | NDK (from `.note.android.ident`) | Toolchain | LOAD alignment (arm64) |
|---|---|---|---|
| libflutter.so | r28c (13676358) | clang 19.0.1 | 64 KB |
| libapp.so | – (Dart AOT) | – | 64 KB |
| libmediakitandroidhelper.so | r26b (10909125) | clang 17.0.2 | 16 KB |
| libdatastore_shared_counter.so | r25c (9519653) | clang 14.0.7 | 16 KB |
| libmpv.so | r25c (9519653) | – (prebuilt) | 16 KB |

The project's default NDK is 28.2.13676358 (Flutter). `extractNativeLibs="false"`.

### Q11. Native libraries linking non-public system libraries?
- **Answer: No** · **Status: PASS**
- **Evidence:** `llvm-readelf -d` NEEDED entries for every `.so` contain only public NDK libraries: `libc`, `libm`, `libdl`, `liblog`, `libandroid`, `libEGL`, `libGLESv2`, `libjnigraphics`, `libOpenSLES`.

### Q12. Hidden, private or restricted Android/Google APIs?
- **Answer: None found** · **Status: PASS** (static scan; `veridex` not run)
- **Static:** a DEX string scan found no `setHiddenApiExemptions`, `dalvik.system.VMRuntime`, `ActivityThread`, `android.os.SystemProperties` or `com.android.internal`. It found one generic `getDeclaredMethod` and one `sun.misc.Unsafe` reference, both typical library reflection.
- **Runtime:** no `hiddenapi` warnings for the app in logcat during today's sessions.
- **Recommendation:** run Google's `veridex` for a definitive report.

### Q13. Upgrade from the previous Jio release without uninstalling, data preserved?
- **Answer: No (with the current version code)** · **Status: FAIL**
- **Evidence:**
  - Installing the final APK (versionCode **1**) over the previous Jio build (1.0.3, versionCode **67**, same signing key) fails with `INSTALL_FAILED_VERSION_DOWNGRADE: Update version code 1 is older than current 67`.
  - An upgrade with an increasing code (1 → 67) succeeded in place, and the user stayed logged in (`SPLASH_TRACE … isLoggedIn=true`). The upgrade mechanism and data preservation work.
- **Cause:** the build intentionally uses `1.0.0+1` (uncommitted edits in `pubspec.yaml` and `app_constant.dart`).
- **Resolution:** rebuild with a versionCode above every previously uploaded Jio version (46, 51 and 67 are known), e.g. `--build-name 1.0.4 --build-number 68`.

### Q14. Already published on Google Play – same package?
- **Answer: Yes – same package `com.filmytell.ott`** · **Status: PASS**
- **Evidence:** Play page `https://play.google.com/store/apps/details?id=com.filmytell.ott` returned HTTP 200, titled "Filmytell - Apps on Google Play", updated Nov 25, 2026. `AppConstant.playStoreLink` points to the same ID.
- **Note:** the Jio APK is the `jio` product flavor of the same package, signed with the same key.

### Q15. APK size, installed size and ROM footprint?
- **Answer: APK 77.81 MiB; installed code 77.8 MiB; data size Not Verified** · **Status: PENDING**
- **Evidence:** `ls -l` of the APK (81,588,085 B); `du -sk /data/app/…` (79,704 KiB) for installed code. App data and cache need root or populated `diskstats`.
- **Storage context:** `df /data`: 10 GB, 7 % used on the emulator. Offline downloads are disabled on Jio, so data growth is mainly preferences and image cache.

### Q16. Average and peak RAM (PSS)?
- **Answer: avg 150.9 MB, peak 229.3 MB PSS** · **Status: PASS** (no limit was specified)
- **Per phase:** see the table above. Playback PSS was 173–220 MB.

### Q17. Accessible open-source libraries and licenses screen?
- **Answer: No** · **Status: FAIL**
- **Evidence:** `lib/app/pages/profile page/component/in_app_licenses_page.dart` exists but nothing in `lib/` references it (no route, menu or `showLicensePage`).
- **Resolution:** add a Profile entry that opens it (or Flutter's `showLicensePage`) and is reachable by remote. Estimate: under 1 day.

### Q18. Privacy policy screen, remote navigation, review evidence?
- **Answer: Yes (screen and remote navigation); review evidence not available** · **Status: PASS**
- **Evidence:**
  - Profile → Privacy Policy opens `in_app_privacy_policy_page.dart`.
  - Tested by remote: D-pad Down scrolls the text (`OttTvKeyScroll`, commit `ad811e5`), and Back returns to Profile with focus restored.
  - Terms & Conditions behaves the same way.
- **Not available:** no documented legal or privacy review record was found in the repository.

### Q19. Security checks – critical or blocker vulnerabilities?
- **Answer: Not Verified (no formal audit); issues found** · **Status: FAIL**
- **Issues found:**
  1. **High:** auth token and user data in unencrypted `SharedPreferences` (Q4).
  2. **High:** cleartext HTTP allowed globally (Q4).
  3. **Medium:** a hard-coded Google API key in source (`lib/app/core/constant/app_constant.dart:4`); it should be restricted in the Google Cloud console.
  4. **Medium:** `allowBackup` defaults to true.
  5. **Low:** release logs are enabled (Q23).
- **Not issues:** the Razorpay live key ID is public by design. R8 obfuscation is on.
- **Not performed:** penetration testing, MobSF/static SAST, dependency CVE scan.

### Q20. STB boot-time increase below 2%?
- **Answer: Not Verified** · **Status: PENDING**
- **Reason:** this needs physical STB measurements before and after install. Emulator boot time is not representative.
- **Supporting evidence:** the merged manifest declares no `BOOT_COMPLETED` receiver, so the app does not start at boot. Its only receivers are FCM (unused on Jio, since Firebase isn't initialized), Razorpay deep link and AndroidX profile installer. Impact is therefore expected to be negligible, but it is unmeasured.

### Q21. Dependence on external peripherals?
- **Answer: No – operable with the standard remote only** · **Status: PASS**
- **Evidence:**
  - All peripheral features are `required="false"` (Q3).
  - Remote-only testing passed: D-pad Up/Down/Left/Right, OK/Center, Back for login (on-screen keypad), home, search (system keyboard), wallet, details, trailer and movie player, Mini Series player, Profile, Privacy Policy, App Tour and logout.
  - A physical keyboard is optional; the MacBook keyboard also works on the emulator once `hw.keyboard=yes`.

### Q22. Storage monitoring – stop storing data when free space is below 20%?
- **Answer: No** · **Status: FAIL**
- **Evidence:**
  - A native `storageStats` method computes `isStorageLow` at under 20 % free (`android/app/src/main/kotlin/com/filmytell/ott/MainActivity.kt:236-250`), but **no Dart code calls it**. Dart uses only `availableBytes` before downloads (`lib/app/core/services/download_service.dart:30-56`).
  - Mitigation: offline downloads are disabled on Jio (`lib/app/provider/offline_download_provider.dart:282`).
  - The image cache and preferences are not gated.
- **Resolution:** call `storageStats` at startup and before cache writes; cap or clear the image cache when `isStorageLow`. Estimate: 1 day.

### Q23. Release logging – debug/verbose disabled, sensitive data excluded?
- **Answer: Debug logs not disabled; sensitive data excluded** · **Status: FAIL**
- **Evidence:**
  - About 110 `debugPrint` calls run unconditionally in release. `SPLASH_TRACE`, `LOGIN_TRACE` and stack traces are visible in release logcat.
  - The network logger is a no-op (`lib/app/core/network/api_helper.dart` `_logRequest` / `_logResponse` are empty).
  - Purchase logs are debug-only (`movie_wallet_purchase_log.dart`, `kDebugMode`).
  - No phone number, OTP or bearer token appeared in captured release logs (0 matches).
- **Resolution:** override `debugPrint` to a no-op in release (`if (kReleaseMode) debugPrint = (_, {wrapWidth}) {};`). Estimate: under 1 day.

### Q24. R8 / ProGuard minification in the release build?
- **Answer: Yes** · **Status: PASS**
- **Evidence:** `android/app/build.gradle.kts:145-148` (`isMinifyEnabled = true`, `isShrinkResources = true`, `proguardFiles(...)`); `build/app/outputs/mapping/jioRelease/mapping.txt` (296,631 lines), plus `seeds.txt`, `usage.txt` and `configuration.txt`.

### Q25. Icon, TV banner and launcher assets per Jio UX guidelines?
- **Answer: Not Verified (guidelines not provided)** · **Status: PENDING**
- **Assets:**
  - TV banner `@drawable/tv_banner` at 320×180 px (`android/app/src/jio/res/drawable-xhdpi/tv_banner.png`, also in `main`).
  - Launcher icon `@mipmap/ic_launcher` (mdpi–xxxhdpi; xxxhdpi 512×512).
  - Leanback launchable with banner confirmed by `aapt2`.

### Q26. Regression testing, analyzer, runtime exceptions, crashes, ANRs?
- **Answer: Completed; open issues listed** · **Status: PASS**
- **Checks:**
  - `flutter analyze`: **0 errors** (warnings and infos are pre-existing style items).
  - `flutter test`: **584 passed, 30 failed**. All 30 already failed before the merge on `final_jio_store`/`final_ott`, or only affect phone and desktop layouts.
  - App crashes 0, ANRs 0 in today's sessions.
  - One emulator process crash during playback (host GPU error, not app-attributed).
- **Open defect:**
  - **Symptom:** right after login, focus starts on the side rail, and D-pad Right from the rail does not enter the home content. Opening Home from the rail with OK recovers.
  - **Likely cause:** `lib/app/route/tv_dialog_focus_observer.dart:17` (default-focus observer, applied to all routes) focuses the first item in reading order before Home's own autofocus.
  - **Fix:** limit the observer to dialogs and bottom sheets (`PopupRoute`).
- **Runtime warnings:** `google_fonts` TLS fetch failures (handled), and a Flutter notice that the Impeller opt-out (`EnableImpeller=false`) will be removed in a future release.

### Q27. Accessibility – labels, focus indicators, screen readers, readability, remote navigation?
- **Answer: Partial; screen reader Not Verified** · **Status: PENDING**
- **Evidence:**
  - Visible focus rings and highlights on all tested screens.
  - Remote navigation works (Q21).
  - TV design canvas at 540 logical px with large type (`ott_tv_app_shell.dart` `TvDesignViewport`).
  - 18 `Semantics` widgets and 125 `semanticLabel` / `semanticsLabel` / `tooltip` uses in `lib/`.
- **Not tested:** TalkBack.
- **Known gaps:** detail-page poster galleries and the login clear (×) icon are not focusable.

### Q28. Custom in-app keyboard or native Android keyboard?
- **Answer: Both** · **Status: INFO**
- **Evidence:**
  - Login mobile number and OTP use a **custom on-screen numeric keypad** (`lib/app/pages/sign in page/LoginCard.dart`, `_TvNumberPad`), which also accepts remote number keys.
  - All other text fields (search, coupon, gift code, wallet amount, profile, address, review) use the **native Android IME** (Gboard on the emulator), opened by focus or OK (`lib/app/widgets/customtextfield.dart`).

---

## Remote-control test log (emulator, release APK)

| Area | Result |
|---|---|
| Splash and launch (cold ×3, warm, after clear data, after force stop) | PASS |
| Mobile number via D-pad keypad; OK on the field moves to the keypad | PASS |
| OTP entry, backspace, verify | PASS |
| Native keyboard open (OK/focus) and close (Back) – search, wallet amount | PASS |
| D-pad Up/Down/Left/Right, Center/Enter, Back | PASS |
| Focus visibility and restoration after Back | PASS |
| Horizontal and vertical scrolling (home rows, grids, profile, policy text) | PASS |
| Home after login: Right from rail into content | **FAIL** (Q26 open defect) |
| Movie details, trailer player (play/pause, seek ±10 s, Back releases player) | PASS |
| Rented movie playback (≈ 90 s) | PASS until the emulator process exited |
| Mini Series player, episode sheet, next episode | PASS (earlier session, same build line) |
| Profile, Notifications (nested Back), Privacy Policy, Terms, App Tour, Mini Series Gifts, Purchase History | PASS |
| Licenses screen | FAIL – not reachable (Q17) |
| Logout, then Back on login exits to launcher; relaunch | PASS |
| Payments | Not executed (no real-money transactions); Razorpay checkout reachable, exited with "Yes, exit" |

---

## Submission readiness

**NOT READY FOR JIO STORE SUBMISSION.**

Blocking:
1. **Version code 1** is lower than earlier Jio builds (46/51/67): upgrades fail (Q13).
2. Plain-text token storage and app-wide cleartext HTTP (Q4, Q19).
3. No reachable licenses screen (Q17).
4. Debug logs enabled in release (Q23).
5. Storage below 20 % is not enforced (Q22).
6. 24-hour stability test not executed (Q5).
7. Open D-pad defect after login (Q26).

Also needs a **physical Jio STB**: GMS-free behaviour (Q6), boot impact (Q20), hardware playback, CPU and RAM.

Unknown Jio requirements (cannot be decided from code): API 23 support (Q7), Leanback framework (Q8), voice search (Q9), NDK level (Q10), UX asset specs (Q25).

---

## Final answers (copy into the Jio Store form)

1. Yes (emulator: avg 2.2 %, peak 29 % CPU)
2. Yes (emulator: cold start ≤ 0.26 s to first frame, login screen in 2.0 s)
3. No sensitive permissions (INTERNET, ACCESS_NETWORK_STATE, WAKE_LOCK only)
4. No
5. Not Verified
6. Not Verified (GMS libraries bundled; Firebase disabled on Jio; GMS-free STB not tested)
7. No (minSdk 24)
8. No (custom Flutter TV UI with Leanback launcher/banner)
9. No
10. Not Verified against requirement (arm64-v8a, armeabi-v7a; NDK r25c/r26b/r28c)
11. No (only public NDK libraries)
12. No (none found in static/runtime scan)
13. No (versionCode 1 < 67, downgrade rejected)
14. Yes (same package com.filmytell.ott on Google Play)
15. APK 77.81 MiB; installed code 77.8 MiB; data Not Verified
16. PSS avg 150.9 MB, peak 229.3 MB (emulator)
17. No
18. Yes (screen exists and works by remote; review evidence not available)
19. Not Verified (no formal audit; high/medium findings listed)
20. Not Verified (needs physical STB; no boot receiver)
21. No (remote only)
22. No
23. No (debug logs on in release; no sensitive data found)
24. Yes
25. Not Verified (guidelines not provided)
26. Yes – completed (0 analyzer errors, 0 app crashes/ANRs; 1 open navigation defect)
27. Not Verified (focus indicators yes; TalkBack not tested)
28. Both (custom numeric keypad for login/OTP; native Android keyboard elsewhere)
