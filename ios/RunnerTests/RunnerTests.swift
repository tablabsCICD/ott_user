import Flutter
import StoreKit
import StoreKitTest
import UIKit
import XCTest

class RunnerTests: XCTestCase {

  func testExample() {
    // If you add code to the Runner application, consider adding tests here.
    // See https://developer.apple.com/documentation/xctest for more information about using XCTest.
  }

}

/// Apple wallet recharge against the local StoreKit configuration
/// (ios/StoreKit/Filmytell.storekit). Purchases are simulated by Xcode's
/// StoreKit test environment: no Apple account, no App Store, no money.
///
/// These check the StoreKit side the Flutter code relies on: product IDs and
/// type, the appAccountToken carried on each transaction, and that a paid
/// transaction stays unfinished (and is re-offered) until it is finished.
/// Backend verification is not exercised: locally signed transactions are
/// not valid App Store transactions.
@available(iOS 16.0, *)
final class AppleWalletStoreKitTests: XCTestCase {
  private static let productIds: Set<String> = [
    "com.filmytell.wallet.99",
    "com.filmytell.wallet.199",
    "com.filmytell.wallet.499",
    "com.filmytell.wallet.999",
  ]

  /// Same format as AppleIapService.accountTokenFor(7) in Dart.
  private let accountToken = UUID(uuidString: "46494c4d-5459-4000-8000-000000000007")!

  private var session: SKTestSession!

  override func setUpWithError() throws {
    let config = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("StoreKit/Filmytell.storekit")
    session = try SKTestSession(contentsOf: config)
    session.resetToDefaultState()
    session.clearTransactions()
    session.disableDialogs = true
    session.askToBuyEnabled = false
    session.failTransactionsEnabled = false
  }

  override func tearDown() {
    session?.clearTransactions()
    session = nil
  }

  private func product(_ id: String) async throws -> Product {
    let products = try await Product.products(for: [id])
    return try XCTUnwrap(products.first, "product \(id) not found")
  }

  private func unfinishedIds() async -> Set<UInt64> {
    var ids = Set<UInt64>()
    for await result in Transaction.unfinished {
      if case .verified(let transaction) = result { ids.insert(transaction.id) }
    }
    return ids
  }

  func testAllWalletPacksLoadAsConsumablesWithPrices() async throws {
    let products = try await Product.products(for: Self.productIds)
    XCTAssertEqual(Set(products.map(\.id)), Self.productIds)
    let prices = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0.price) })
    XCTAssertEqual(prices["com.filmytell.wallet.99"], 99)
    XCTAssertEqual(prices["com.filmytell.wallet.999"], 999)
    for product in products {
      XCTAssertEqual(product.type, .consumable, product.id)
      XCTAssertFalse(product.displayPrice.isEmpty, product.id)
    }
  }

  func testPaidTransactionStaysUnfinishedUntilFinished() async throws {
    let pack = try await product("com.filmytell.wallet.99")
    let result = try await pack.purchase(options: [.appAccountToken(accountToken)])
    guard case .success(let verification) = result,
      case .verified(let transaction) = verification
    else { return XCTFail("expected a verified purchase, got \(result)") }

    XCTAssertEqual(transaction.productID, "com.filmytell.wallet.99")
    XCTAssertEqual(transaction.appAccountToken, accountToken)
    XCTAssertFalse(verification.jwsRepresentation.isEmpty)
    XCTAssertEqual(verification.jwsRepresentation.split(separator: ".").count, 3)

    // Not finished yet (backend not confirmed): StoreKit keeps offering it,
    // which is what recovery after a crash or restart relies on.
    let pendingBefore = await unfinishedIds()
    XCTAssertTrue(pendingBefore.contains(transaction.id))

    await transaction.finish()
    let pendingAfter = await unfinishedIds()
    XCTAssertFalse(pendingAfter.contains(transaction.id))
  }

  func testTwoPurchasesAreSeparateTransactions() async throws {
    let pack = try await product("com.filmytell.wallet.99")
    var ids: [UInt64] = []
    for _ in 0..<2 {
      let result = try await pack.purchase(options: [.appAccountToken(accountToken)])
      guard case .success(.verified(let transaction)) = result else {
        return XCTFail("expected a verified purchase")
      }
      ids.append(transaction.id)
      await transaction.finish()
    }
    XCTAssertEqual(Set(ids).count, 2)
  }

  func testFailedPurchaseCreatesNoTransaction() async throws {
    session.failTransactionsEnabled = true
    session.failureError = .unknown
    let pack = try await product("com.filmytell.wallet.99")
    do {
      _ = try await pack.purchase()
      XCTFail("purchase should fail")
    } catch {
      // Expected: the Flutter plugin reports PurchaseStatus.error.
    }
    let pending = await unfinishedIds()
    XCTAssertTrue(pending.isEmpty)
  }

  func testAskToBuyIsPendingWithoutATransaction() async throws {
    session.askToBuyEnabled = true
    let pack = try await product("com.filmytell.wallet.99")
    let result = try await pack.purchase(options: [.appAccountToken(accountToken)])
    guard case .pending = result else {
      return XCTFail("expected .pending, got \(result)")
    }
    let pending = await unfinishedIds()
    XCTAssertTrue(pending.isEmpty, "nothing to credit until approved")
  }
}
