# Apple wallet purchase verification contract

Updated 2026-12-03 to match what the iOS app (`final_iOS`) actually sends, and
the endpoints the production backend now publishes
(`https://filmytell.com/ott/v2/api-docs`).

## What the app sends

`POST /api/apple-iap/verify-wallet-purchase` with the user's JWT
(`AppleIapWalletPurchaseRequest`):

```json
{
  "userId": 5,
  "platform": "IOS",
  "productId": "com.filmytell.wallet.99",
  "transaction_id": "2000001204242986",
  "verificationData": "<base64 App Store app receipt>",
  "signedTransactionInfo": "<StoreKit 2 signed transaction (JWS)>"
}
```

- `signedTransactionInfo` is sent whenever StoreKit provides it: for a live
  purchase, and for a transaction recovered after a restart. It is never
  logged or stored on the device.
- `wallet_amount` is **not** sent. The wallet amount must come from the
  server's product-to-amount map, never from the client.
- `userId` is correlation only. Resolve the wallet owner from the JWT.
- Each transaction carries an `appAccountToken` chosen by the app:
  `46494c4d-5459-4000-8000-` followed by the Filmytell user ID as 12 hex
  digits. The app does **not** call `POST /api/apple-iap/account-token` yet
  (see open questions).

Product IDs (must match App Store Connect exactly): `com.filmytell.wallet.99`,
`.199`, `.499`, `.999`. Bundle ID: `com.filmytell.ott`.

## What the app expects back

The app finishes the StoreKit transaction only after a `200` response with:

```json
{
  "success": true,
  "transactionId": "2000001204242986",
  "creditedAmount": 99,
  "requestedAmount": 99,
  "alreadyProcessed": false,
  "walletBalance": 1099
}
```

Fields may also be inside `data`. Rules the app applies:

| Response | App behaviour |
|---|---|
| `200`, `success: true`, same `transactionId` | Credited: finish the transaction, refresh the wallet. |
| same, with `alreadyProcessed: true` | Finish; tell the user it was already added (no new-credit message). |
| `200` without `success: true`, or a different `transactionId` | Rejection: keep unfinished, retry on launch / "Check again", support after 3. |
| `5xx`, `401`, `403`, `408`, `429`, timeout, offline | Temporary: keep unfinished, retry with backoff (15 s, 1 m, 5 m, 15 m) and on reconnect/resume. |
| other `4xx` (including `409`) | Rejection (as above). |

`creditedAmount` is shown to the user only when the backend returns it; the
app never assumes the pack price was credited.

## Backend requirements

1. **Idempotency.** Unique constraint on `(payment_platform,
   external_transaction_id)`. Verify, credit, ledger entry and delivery mark in
   one database transaction. A replay returns `200` with `success: true`,
   the same `transactionId`, and `alreadyProcessed: true`, **not** `409`.
   (A `409` keeps the transaction unfinished on the device and ends up as
   "contact support" even though the user was credited.)
2. **Verification.** Prefer `signedTransactionInfo`: verify Apple's signature
   chain locally or call App Store Server API *Get Transaction Info* for
   `transaction_id`. Check bundle ID, product ID, product type (consumable),
   revocation, and that the transaction was not delivered to another user.
   Use `verificationData` (receipt) only as a fallback; `verifyReceipt` is
   deprecated by Apple.
3. **Environment.** Route by the environment inside the verified transaction.
   The production backend must accept Sandbox transactions, because App Review
   and TestFlight purchases are Sandbox. To avoid crediting real wallets with
   Sandbox money, store `environment` on every credit and either restrict
   Sandbox credits to an allowlist of test/reviewer accounts or mark them for
   exclusion from settlement and reporting.
4. **Owner check.** If the transaction's `appAccountToken` is present and
   does not belong to the JWT user, reject (do not credit whoever is signed
   in).
5. **Refunds.** Handle App Store Server Notifications V2 (`REFUND`,
   `REVOKE`) at `POST /api/apple-iap/notifications` and reverse or flag the
   credit.
6. **Logging.** Never log the JWS, receipt, JWT or keys. Log product,
   masked transaction ID, environment and result code.

## Open questions for the backend team

- `POST /api/apple-iap/account-token`: what does it return, and does
  verification require the transaction's `appAccountToken` to equal a token
  it issued? If yes, the app must call it before every purchase. That is a
  small app change once the response format is known. Until then the app's
  own token (above) is used.
- `GET /api/apple-iap/transactions/{id}` and `POST .../{id}/retry`: response
  format. The app could use them to show the server-side state of a pending
  payment and to resolve an ambiguous result without a second verify call.
- `wallet_amount` in the request schema: confirm the server ignores it (or
  only cross-checks it) and never credits a client-supplied amount.
- Are Sandbox purchases currently credited to production wallets?
