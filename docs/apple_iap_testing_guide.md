# Apple IAP wallet recharge: testing without real money

Three ways to test, none of which charges a real card:

| Method | What it proves | Needs |
|---|---|---|
| Automated tests | App logic: verification, finish-after-credit, recovery, duplicates, owner checks, messages | Nothing (run on any Mac) |
| StoreKit Testing (Xcode) | StoreKit behaviour, product IDs, purchase sheet, cancel/fail/Ask to Buy | Mac + simulator or device. **Backend verification will fail by design** (locally signed transactions) |
| Sandbox / TestFlight | The full flow including Apple's servers and the backend | Physical iPhone, Sandbox Apple Account, App Store Connect products in "Ready to Submit", backend that accepts Sandbox |

## 1. Automated tests

```bash
flutter test test/apple_iap_recovery_test.dart test/apple_iap_models_test.dart test/apple_receipt_service_test.dart
flutter build ios --simulator --debug
cd ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner \
  -destination 'platform=iOS Simulator,name=<an iPhone simulator>' -only-testing:RunnerTests
```

The Xcode tests (`ios/RunnerTests/RunnerTests.swift`) buy against
`ios/StoreKit/Filmytell.storekit` with `SKTestSession`.

## 2. StoreKit Testing in Xcode (UI only)

1. Open `ios/Runner.xcworkspace`. Product > Scheme > Edit Scheme > Run >
   Options > StoreKit Configuration: choose `StoreKit/Filmytell.storekit`.
   Do not commit this scheme change; it would make every Xcode run use local
   StoreKit.
2. Run on a simulator, sign in, open Wallet > Recharge.
3. Check: four packs with prices; Buy opens the Apple sheet; Cancel shows
   "Payment Cancelled"; Debug > StoreKit > Manage Transactions shows the
   transaction as unfinished.
4. Expected: the backend rejects the local transaction, so the app shows
   "Payment Confirmation Pending" (or "Payment Under Review") and **no
   wallet credit**. This
   proves an unverified payment is never credited. Clear the transaction in
   Manage Transactions afterwards.
5. Editor > Fail Transactions / Enable Ask to Buy / Interrupted Purchases to
   test those paths.

## 3. Sandbox (real Apple flow, test money)

Prerequisites:
- App Store Connect: the four consumables exist with these exact IDs and are
  at least "Ready to Submit"; Paid Apps agreement active.
- App Store Connect > Users and Access > Sandbox: a Sandbox Apple Account
  (use a fresh email; Region India for ₹ prices).
- A Filmytell **test** user account (not a real customer).
- Backend accepts Sandbox transactions (see `apple_iap_backend_contract.md`).

On the iPhone: Settings > Developer > Sandbox Apple Account (iOS 18+), or
sign in when the purchase sheet asks. Install a development build from Xcode
(no StoreKit configuration selected) or a TestFlight build.

| # | Scenario | Steps | Expected |
|---|---|---|---|
| 1 | Products | Open Wallet > Recharge | ₹99/₹199/₹499/₹999 with Apple's localized price |
| 2 | Success | Buy ₹99, confirm in sheet | "Confirming Your Payment" then "Wallet Recharge Successful" with the backend's credited amount; balance and history updated; console shows `PURCHASE_INITIATED`, `CREDIT_STATUS walletCreditStatus=CREDITED`, then `TRANSACTION_FINISHED` |
| 3 | Cancel | Buy, then cancel the sheet | "Payment Cancelled"; no verify call |
| 4 | Offline after payment | Confirm payment, immediately enable Airplane Mode | "Payment Confirmation Pending" with the transaction reference; "Pending recharges" on Recharge; reconnect: credited once, section gone |
| 5 | App killed after payment | Confirm payment, force-quit before the dialog | Relaunch: `RECOVERY_STARTED reason=launch`, `STATUS_REQUEST`, credited once, "Wallet Recharge Successful" dialog |
| 5b | Account token unavailable | Block `api/apple-iap/account-token` (e.g. offline before tapping Buy) | "Purchase could not start"; no Apple sheet |
| 6 | Double tap | Tap Buy rapidly | One sheet, one transaction |
| 7 | Second purchase | Buy ₹99 twice (separately) | Two credits, two history rows |
| 8 | Logout during payment | Confirm payment, log out before credit, log in as another test user | Not credited to the second user; logging back in as the first user credits it |
| 9 | Ask to Buy | Sandbox account settings > enable Ask to Buy (or Family) | "Purchase pending", no credit until approved |
| 10 | Credit pending | Backend returns `CREDIT_PENDING` | "Payment Confirmation Pending"; "Check Recharge Status" calls status + retry; transaction stays unfinished until `CREDITED` |

Collect evidence: screenshots of dialogs and the wallet, plus the
`[APPLE_IAP]` lines from the Xcode / Console.app log (they contain no receipt,
JWS or token data).

## 4. TestFlight

Archive and upload from Xcode (Product > Archive). TestFlight purchases use
the Sandbox and are free. Repeat the Sandbox table with an internal tester.
Do not submit for review until all rows pass.
