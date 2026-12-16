# Filmytell Android TV: Keyboard and Remote (DPAD) Fix Report

Branch: `final_tv` (worktree `ott_wt_ios`). Date: 15 Dec 2026. Nothing was committed, pushed or uploaded.
Test device: Android TV emulator `Jio_STB_TV_Emulator` (Google Android TV, API 34, 1920×1080, density 320 = 960×540 logical), driven from the Mac with `adb input keyevent`. This sends the same key codes as the Mac keyboard or a remote.

## 1. Root causes

| # | Symptom | Cause | Kind |
|---|---|---|---|
| 1 | Mac keyboard digits do nothing on the login and OTP screens | On TV, focus is on the on-screen number-pad keys and the number is shown in a display box (no text field). The card's key handler `_handleTvCredentialKey` handled only Select/Enter. Digit keys (0–9, numpad 0–9) and Backspace/Delete reached no handler. TV remotes with number buttons send the same key codes, so they were affected too. | App |
| 2 | Numpad Enter does nothing | The central TV key set `OttTvRemoteKey.activate` and the shell shortcuts did not include `numpadEnter`. 8 widgets also checked Enter themselves without it. | App |
| 3 | Escape does not go back | The TV shell mapped Escape to Flutter's generic `DismissIntent`. Each page route has its own (disabled) DismissIntent action nearer the focus, so the shell's handler never ran. The handler also called `Navigator.of(context)` from a widget that sits above the app Navigator. | App |
| 4 | Right arrow cannot leave the side menu (focus stuck) | The menu stored "the last content control" from global focus changes. Right after a page opens, the focus is the page's route scope (a `FocusScopeNode`, not a control), so that scope was stored. Right then "focused" the scope, which handed focus straight back to the menu. | App |
| 5 | First arrow press after a dialog or the feature tour jumps to a random control, or focus is invisible | When the tour or a dialog closes, nothing has focus, only the route scope. Flutter's default directional focus from the whole-screen scope picks an arbitrary control (it was the top-right avatar). | App |
| 6 | The focused profile avatar shows no ring | The avatar used a plain `InkWell`, whose focus highlight is drawn behind the photo. | App |
| 7 | The coupon code field traps the remote | Flutter text fields keep Up/Down for the caret, and `DirectionalFocusIntent` deliberately ignores text fields. | App |
| 8 | Purchase confirmation dialog opens with nothing focused | No autofocus on its Done button. | App |
| 9 | Remote testing in the emulator was erratic: keys landed late and screenshots were stale | The debug build is JIT-compiled on an ARM emulator: frames take 2–9 s (`app_time_stats avg=2395ms, max=9105ms`). | Test setup |

**Emulator configuration is correct.** `~/.android/avd/Jio_STB_TV_Emulator.avd/config.ini` has `hw.keyboard=yes`, `hw.dPad=yes` and `hw.keyboard.charmap=qwerty2`, and the running instance reports `hw.keyboard = true`. The Mac keyboard is forwarded whenever the emulator window has focus. No emulator change was needed.

For keyboard testing, use a **profile** build (`flutter run --profile` or `flutter build apk --profile …`): 18–30 ms frames instead of seconds. The debug build is too slow for reliable remote testing.

## 2. Fixes (reusing the existing TV focus architecture; no new global key handlers)

| File | Change |
|---|---|
| `lib/app/pages/sign in page/LoginCard.dart` | `_handleTvCredentialKey`: digits (top row and numpad) type through the existing `_appendTvDigit`; Backspace/Delete erase through `_removeTvDigit`. Key-down only for digits (one press, one digit; key-repeat allowed for erase). Ignored while a request is in flight or while a real text field has focus. The 10-digit and 6-digit limits, validation, OTP auto-verify and the `_authRequestInFlight` duplicate guard are reused unchanged. Numpad Enter added to the Select/Enter check. The TV cursor blink now runs only while the TV keypad layout is shown. Phone layout: form validation runs again before the toast (final_ott behaviour). |
| `lib/app/widgets/ott_tv_app_shell.dart` | `numpadEnter` added to `OttTvRemoteKey.activate` and the shell shortcuts. Escape, Back, browser-back and gamepad-B now map to a TV-only `_TvBackIntent` handled only by the shell. The shell first hides the on-screen keyboard if a text field is being edited, otherwise calls `navigatorKey.currentState.maybePop()`, which is the same path as the remote's Back. New `_TvDirectionalFocusAction`: when nothing concrete has focus, the first arrow press focuses the page's first control; otherwise it behaves exactly like Flutter's default, including not taking arrows inside text fields. |
| `lib/app/pages/NavigationPage.dart` | The focus tracker ignores `FocusScopeNode`s, and so does the Right handler. If nothing lies directly to the right, Right falls back to the page control vertically nearest the menu item, so Right always leaves the menu. |
| `lib/app/pages/home page/HomePage.dart` | Profile avatar on TV: `OttTvFocus` (visible ring; OK/Enter opens Profile). Phones keep the `InkWell`. |
| `lib/app/widgets/coupon_section_widget.dart` | On TV, Up/Down leave the coupon field (same pattern as TV's `CustomTextField`). |
| `lib/app/widgets/purchase_confirmation_dialog.dart` | Done is autofocused. |
| `movieCard`, `continueWatchMovieCard`, `MovieDetailsPage`, `seriesdetailspage`, `playMoviePage` (2), `ShortsPlayerPage`, `customtextfield` | Numpad Enter accepted wherever Enter is. |
| `test/tv_keyboard_remote_test.dart` (new) | 6 tests: digits (top row and numpad), Backspace/Delete, 10-digit limit, Numpad Enter as OK, Escape as Back, first-arrow focus. |

## 3. Supported keys

| Mac keyboard | TV remote | Action | Status |
|---|---|---|---|
| ↑ ↓ ← → | DPAD | Move focus | PASS (emulator) |
| Enter / Return | Select / OK | Activate | PASS (emulator) |
| Numpad Enter | n/a | Activate | PASS (emulator + test). Was broken |
| 0–9, numpad 0–9 | Number buttons | Enter the number / OTP | PASS (emulator + tests). Was broken |
| Backspace / Delete | n/a | Erase a digit | PASS (emulator + tests). Was broken |
| Escape | Back | Hide keyboard → close dialog → go back | PASS (emulator + test). Was broken |
| Tab / Shift+Tab | n/a | Next / previous control | PASS (Tab, emulator); Shift+Tab not tested |

## 4. Emulator test results (profile build, keys sent as hardware key events)

| Flow | Result | Evidence |
|---|---|---|
| Launch from the TV launcher | PASS | `LEANBACK_LAUNCHER` resolves (the old 1.0.3 install had no TV launcher entry) |
| Login: initial focus on keypad "1" | PASS | screenshot |
| Typing `9876543210` from the keyboard | PASS | shown as "98765 43210", stops at 10 digits |
| Backspace / Delete | PASS | 98765 4321 → 98765 432 |
| Numpad Enter on a keypad key | PASS | adds the digit |
| Send OTP with an incomplete number | PASS | toast "Please enter a valid mobile number"; focus stays on Send OTP; no request sent |
| Arrows inside the card (keypad walls, row moves) | PASS | |
| Skip & Browse as Guest by keyboard | PASS | |
| First arrow after the tour or a dialog | PASS (after fix) | focus lands on a visible control |
| Side menu ↔ page | PASS (after fix) | Left enters the menu; Right returns to the page |
| Avatar focus ring | PASS (after fix) | |
| Escape on a menu page (Profile, Wallet) | PASS (after fix) | returns to Home |
| Remote Back on Home | PASS | "Close app?" opens once (no double back), Cancel focused |
| Escape inside that dialog | PASS | closes only the dialog; focus restored |
| Search: hardware typing, on-screen keyboard | PASS | Android TV keyboard shown |
| Search: Escape hides the keyboard but keeps the text; Down leaves the field | PASS | |
| **Send OTP with a real number, OTP entry, Verify, Home after login** | **NOT TESTED** | Needs a test account. TV builds use production, and sending an OTP to an unknown number is not acceptable. The OTP step uses the same keypad and the same (fixed) key handler. |
| **Home content rows, cards, details, focus back to the card** | **NOT TESTED** | The guest Home is empty by design (no dashboard load without a user, also before this work). Needs a logged-in test account. |
| Physical TV and remote | NOT TESTED | no device |

## 5. Automated checks

- `dart analyze lib test`: **0 errors** (681 info/warnings: unused code, style).
- `flutter test`: **903 passed, 2 skipped, 1 failed** (see the sync report §6; the failure is a web-only test-harness issue).
- `test/tv_keyboard_remote_test.dart`: 6/6.
- TV release APK and AAB build (see the sync report).

## 6. Remaining issues

1. Logged-in flows (OTP entry and verify, Home rows, details, focus return) need a **test account**: a production test number, or `FILMYTELL_API_ENV=test` plus a staging account.
2. **The guest Home is empty** (no message). This is product behaviour: Home loads nothing without a user. Recommendation: show public rows (the public Top Ten / Latest APIs are already in the app) or a "Sign in to watch" panel.
3. Search as a guest says "Your session has expired. Please log in again." That message is misleading for someone who never logged in.
4. Shift+Tab was not exercised on the emulator.
