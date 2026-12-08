# Apple wallet purchase contract (iOS)

Updated 2026-12-07 for the iOS app on `final_iOS`. Base URL:
`https://filmytell.com/ott/`. Every call carries the user's JWT
(`Authorization: Bearer ...`).

The response formats below follow the backend team's Apple IAP integration
contract (received 2026-12-07). Swagger still publishes no response schemas.

## 1. Account token (before every purchase)

`POST /api/apple-iap/account-token`, body `{}`.

The app reads `data.appAccountToken` (top-level `appAccountToken` is also
accepted). It must be a UUID. The app passes it to StoreKit as the
transaction's `appAccountToken` (`PurchaseParam.applicationUserName`, which
`in_app_purchase_storekit` 0.4.17 forwards to StoreKit 2 as
`.appAccountToken`) and stores `token -> userId` on the device (Keychain), so
a transaction delivered later can be attributed to its account.

If the call fails, or returns no valid UUID, the purchase is **not started**
(the user sees "Purchase could not start ... You have not been charged").
The app never falls back to a locally made token for new purchases.

Builds before this change used a locally derived token:
`46494c4d-5459-4000-8000-` + the Filmytell user ID as 12 hex digits. The app
still recognises it for transactions made by those builds.

## 2. Verify a purchase

`POST /api/apple/verify`:

```json
{
  "platform": "IOS",
  "productId": "com.filmytell.wallet.99",
  "transactionId": "2000001204242986",
  "transaction_id": "2000001204242986",
  "signedTransactionInfo": "<original StoreKit 2 JWS>"
}
```

- Both `transactionId` (published spec) and `transaction_id` (Swagger DTO
  `AppleIapWalletPurchaseRequest`) are sent, always as strings.
- No wallet amount and no user ID are sent. The amount must come from the
  server's product-to-amount map; the owner from the JWT and the
  transaction's `appAccountToken`.
- `signedTransactionInfo` is sent whenever StoreKit provides it (live purchase,
  StoreKit redelivery, unfinished transactions on launch). It is never logged
  or stored.
- `verificationData` (the legacy app receipt) is sent **only when there is no
  JWS**: the backend reads it as the evidence when `signedTransactionInfo` is
  absent. The app never refreshes the receipt during background recovery (a
  refresh can show an Apple ID prompt); a refresh is attempted only during a
  live purchase that has no JWS (StoreKit 1).
- `/api/apple-iap/verify-wallet-purchase` is the same controller method; the
  app uses only `/api/apple/verify`.

## 3. Transaction status and retry (recovery)

- `GET /api/apple-iap/transactions/{transactionId}`: owned transactions only;
  absent, unclaimed and other users' transactions all return `404`.
- `POST /api/apple-iap/transactions/{transactionId}/retry`, body `{}`.
  `?environment=Sandbox` is added **only** for a transaction StoreKit
  reported as Sandbox (the backend defaults to `Production` and uses the
  stored environment for a known transaction). The environment is kept in
  the local pending record.

Recovery of a pending transaction (launch, resume, reconnect, backoff timer,
login/account switch, "Check Recharge Status"): `GET` status.
- `CREDIT_PENDING`: `POST .../retry` (once per attempt).
- `404` and the JWS is on the device: `POST /api/apple/verify`.
- `404` and no JWS: `POST .../retry` (the backend looks the transaction up
  with the App Store Server API and checks the account token).

## 4. What the app reads back

Verify and retry `200`: a flat object. Status `200` and verify/retry `409`:
the same transaction view under `data`. The app reads both locations.

| Field | Use |
|---|---|
| `walletCreditStatus` | `CREDITED`, `CREDIT_PENDING`, `NOT_CREDITED`, `MANUAL_REVIEW_REQUIRED` |
| `paymentStatus` | `VERIFIED` is required for a credit; `REFUNDED` / `REVOKED` override everything; `MANUAL_REVIEW` / `LEGACY_REVIEW` mean review |
| root `success` | `false` (e.g. a `409`) is never a credit |
| `creditedAmount` | Net amount after the backend's iOS deduction; shown in "Wallet Recharge Successful"; never derived from the pack price |
| `duplicate` | Already credited earlier: shown with the "already added" text (`alreadyProcessed` is also accepted) |
| `walletHistoryId` | Logged with the credit (matches `/api/walletHistory/user/{userId}` `id`) |
| `transactionId` / `transaction_id` | If present and different from the request: rejected |
| `requiresSupport`, `status`, `transactionStatus`, `appleStatus` | Not sent by this backend; still read defensively |

If the verify response has no `walletCreditStatus`, the app calls the status
endpoint for it. `success: true` alone is **never** treated as a credit.

### Finish rule

The StoreKit transaction is finished (`completePurchase` /
`SK2Transaction.finish`) **only** when `walletCreditStatus == "CREDITED"`,
`paymentStatus` is `VERIFIED` and the response is not a `409`. Until then the
transaction stays unfinished in StoreKit and in the local pending record.

### Status handling

| Backend result | App behaviour | Customer dialog |
|---|---|---|
| `200` `VERIFIED` + `CREDITED` | Finish; refresh wallet | Wallet Recharge Successful (server `creditedAmount`) |
| `200` `CREDITED` + `duplicate: true` | Finish | Wallet Recharge Successful, "already added" text |
| `CREDIT_PENDING`, no status, unknown status | Keep; backoff 15 s, 1 m, 5 m, 15 m; timer stops after 10 attempts (still re-checked on launch, resume, reconnect, login, manual) | Payment Confirmation Pending + Check Recharge Status |
| `409` / status with `MANUAL_REVIEW_REQUIRED`, `NOT_CREDITED`, `REFUNDED`, `REVOKED`, review payment states | Keep unfinished; never finished as a success; re-checked on launch and on request only; does not block new recharges | Payment Under Review + reference + Contact Support |
| HTTP `400`, `409` without a transaction view, different `transactionId` | Rejection: keep; re-checked on launch and on request; under review after 3 | Pending, then Under Review |
| HTTP `403` | Another account (or owner conflict): never credited; kept for its owner | Payment Under Review |
| HTTP `404` | Unknown / not yet: keep; backoff | Payment Confirmation Pending |
| `401`, `408`, `429`, `500`, `502`, timeout, offline | Temporary: keep; backoff; retried on reconnect/resume | Payment Confirmation Pending |
| StoreKit cancelled | Nothing sent | Payment Cancelled |
| StoreKit error | Nothing sent | Payment Unsuccessful |

While a paid recharge of the signed-in account is still being confirmed
(not under review), a new Apple purchase is not started: the Payment
Confirmation Pending dialog for that transaction is shown instead (same as
Android).

"Restore Purchases" remains as a manual extra (it re-checks pending
transactions, then runs StoreKit restore); it is not the recovery path. The
app-level purchase listener (started at launch) and the launch recovery of
unfinished transactions are.

Product IDs (must match App Store Connect exactly): `com.filmytell.wallet.99`,
`.199`, `.499`, `.999`. Bundle ID: `com.filmytell.ott`.

## 5. Local recharge attempts (wallet history, 2026-12-08)

Same lifecycle as the Android/web wallet history. Buy creates a persistent
attempt (Keychain, `apple_iap_recharge_attempts_v1`) **before** the Apple sheet
opens: local ID, user, product, pack amount, Apple price and currency,
gateway `APPLE_IAP`, stage, Apple transaction ID, wallet history ID,
environment, last checked time and check count. It never changes a balance.

| Stage | Wallet history status | Actions |
|---|---|---|
| initiated / purchasing (this session) | Processing | — |
| initiated / purchasing (after a restart) | Interrupted | Check Payment Status, Dismiss |
| deferred (Ask to Buy) | Pending | Check Payment Status |
| paid (transaction linked) | Payment Confirmation Pending | Check Payment Status |
| credited | Successful (hidden once the backend history has its `walletHistoryId`) | — |
| underReview | Under Review | Check Payment Status, Contact Support |
| refunded (refunded/revoked before credit) | Refunded | — |
| cancelled / notStarted | Cancelled ("Payment not started. No amount was charged.") | — |
| failed (StoreKit error) | Payment Unsuccessful | — |

- The Apple transaction is linked to the attempt whose sheet was opened, else
  the owner's latest open attempt for the product; a transaction without one
  (older build, other device) gets its own entry.
- An attempt without an Apple transaction is never sent to the status API.
  After a successful StoreKit `Transaction.unfinished` query it is closed as
  "not started": wallet purchases are never finished before their credit, so
  a completed payment is always in that list.
- Retention: credited 1 day, other closed attempts 7 days; unresolved for 24 h
  offers Contact Support.

## 6. App Store Server Notifications V2

- Backend endpoint: `POST /api/apple-iap/notifications` (published in the
  production Swagger; no bearer token; body `{"signedPayload": "..."}`).
- Production URL for App Store Connect: `https://filmytell.com/ott/api/apple-iap/notifications`
  (Version 2). **Not verified** in App Store Connect (no access from here).
- Sandbox URL: the isolated Sandbox deployment's
  `https://<staging-host>/ott/api/apple-iap/notifications`. No staging host
  has been provided: **not configured / unknown**.
- Notifications are an extra recovery path only. The app never sends or
  simulates them; StoreKit unfinished-transaction recovery and the status /
  retry routes remain the primary recovery.

## Resolved by the backend contract (2026-12-07)

- `account-token`: `data.appAccountToken`, a stable UUID per user; empty
  body accepted.
- Verify reads `transaction_id` (aliases `transactionId`, `purchaseId`) and
  `productId`; `userId` and `wallet_amount` are optional legacy fields that
  new clients omit.
- Field names and locations: see section 4. `alreadyProcessed` and
  `requiresSupport` are not sent; `duplicate` is.
- Idempotent: duplicate verify/retry returns `200` with `duplicate: true` and
  the original `walletHistoryId`.
- Refunds/revocations: reported through `paymentStatus` (`REFUNDED` /
  `REVOKED`) with `walletCreditStatus` `NOT_CREDITED` (before credit) or
  `MANUAL_REVIEW_REQUIRED` (after credit; no automatic debit).
- Wallet credit is the catalog amount minus a 30% iOS deduction (₹99 pack:
  ₹69.30 credited).

## Still open (release blockers)

1. **Sandbox vs. production.** Production accepts only `Production`
   transactions. App Review and TestFlight purchases are Sandbox and will be
   rejected (`400`) by `https://filmytell.com/ott/`. The app has a single
   hard-coded base URL, so App Review needs a backend-side decision (e.g. an
   isolated Sandbox deployment reachable for the review account, or a
   production fallback to Sandbox verification that never touches real
   wallets). See the backend contract, "Sandbox, TestFlight, and App Review".
2. **Older builds.** Signed proof for a new transaction must carry a token
   issued by the backend; transactions from builds that used the locally
   derived `46494c4d-5459-4000-8000-<userId hex>` token are not accepted on
   the signed path. Any such transaction left unfinished on a device will
   end in Payment Under Review.
3. **Refunded before credit.** The app keeps these unfinished and lists them
   as "Under review". Decide whether the app should finish them and show a
   "refunded, no credit" state instead.
4. **Deduction display.** The recharge screen shows the pack value (e.g.
   "₹99"); the wallet receives the net amount (₹69.30). The success dialog
   shows the net amount, but the pack cards do not mention the deduction.
5. Production schema/migrations, trust roots, App Store Server API keys and
   the V2 notification URL must be confirmed on the production deployment.

## Backend requirements (unchanged)

1. Never log the JWS, receipt, JWT or keys.
2. Keep `POST /add-amount` read-only (no balance or ledger write), as now
   documented.
