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
/// (ios/FilmytellTesting.storekit, also used by the Runner-StoreKitTesting
/// scheme). Purchases are simulated by Xcode's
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
      .appendingPathComponent("FilmytellTesting.storekit")
    session = try SKTestSession(contentsOf: config)
    session.resetToDefaultState()
    session.clearTransactions()
    session.disableDialogs = true
    session.askToBuyEnabled = false
    session.interruptedPurchasesEnabled = false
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

  @available(iOS 17.0, *)
  func testFailedPurchaseCreatesNoTransaction() async throws {
    // iOS 17+: failTransactionsEnabled is no longer supported.
    try await session.setSimulatedError(
      .generic(.unknown), forAPI: StoreKitPurchaseAPI())
    defer {
      Task { try? await self.session.setSimulatedError(nil, forAPI: StoreKitPurchaseAPI()) }
    }
    let pack = try await product("com.filmytell.wallet.99")
    do {
      _ = try await pack.purchase()
      XCTFail("purchase should fail")
    } catch {
      // Expected: thrown before any transaction (the plugin reports it as a
      // PlatformException; the app shows "Recharge Not Started").
    }
    let pending = await unfinishedIds()
    XCTAssertTrue(pending.isEmpty)
  }

  @available(iOS 17.0, *)
  func testThrownUserCancellationCreatesNoTransaction() async throws {
    try await session.setSimulatedError(
      .generic(.userCancelled), forAPI: StoreKitPurchaseAPI())
    let pack = try await product("com.filmytell.wallet.99")
    do {
      let result = try await pack.purchase()
      // Some StoreKit versions report it as a result instead of a throw.
      guard case .userCancelled = result else {
        return XCTFail("expected a cancellation, got \(result)")
      }
    } catch {
      XCTAssertTrue("\(error)".contains("userCancelled"), "\(error)")
    }
    try await session.setSimulatedError(nil, forAPI: StoreKitPurchaseAPI())
    let pending = await unfinishedIds()
    XCTAssertTrue(pending.isEmpty)
  }

  func testInterruptedPurchaseIsDeliveredLaterAndStaysUnfinished() async throws {
    session.interruptedPurchasesEnabled = true
    let pack = try await product("com.filmytell.wallet.199")
    let result = try await pack.purchase(options: [.appAccountToken(accountToken)])
    // An interrupted purchase is not completed yet: no transaction to credit.
    if case .success = result {
      return XCTFail("interrupted purchase should not succeed immediately")
    }
    let interrupted = try XCTUnwrap(
      session.allTransactions().first { $0.productIdentifier == pack.id })
    // Apple resolves the issue (e.g. the customer completes it): the
    // transaction is delivered later and stays unfinished until finished.
    try session.resolveIssueForTransaction(identifier: interrupted.identifier)
    var delivered: Transaction?
    for _ in 0..<50 where delivered == nil {
      for await item in Transaction.unfinished {
        if case .verified(let t) = item, t.productID == pack.id { delivered = t }
      }
      if delivered == nil { try await Task.sleep(nanoseconds: 100_000_000) }
    }
    let transaction = try XCTUnwrap(delivered, "resolved purchase not delivered")
    XCTAssertEqual(transaction.appAccountToken, accountToken)
    await transaction.finish()
  }

  @available(iOS 17.0, *)
  func testPurchaseMadeWhileAppClosedIsFoundAsUnfinished() async throws {
    // Simulates a purchase completed outside the app (or before a crash):
    // the launch recovery finds it through Transaction.unfinished.
    let transaction = try await session.buyProduct(
      identifier: "com.filmytell.wallet.499")
    let pending = await unfinishedIds()
    XCTAssertTrue(pending.contains(transaction.id))
    XCTAssertEqual(transaction.productID, "com.filmytell.wallet.499")
    await transaction.finish()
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

/// Universal Links, native side. Delivers the same NSUserActivity iOS hands
/// to the app when a customer taps a shared https link (once the domain's
/// apple-app-site-association names this app) to the app's live scene
/// delegate, and checks the link reached the uni_links plugin, which streams
/// it to DeepLinkService in Dart. What happens on screen is captured by
/// simulator screenshots taken while this runs (the "ULTEST" lines give the
/// times). Not covered: iOS's own decision to route a link to the app, which
/// needs the production AASA file to be correct.
final class UniversalLinkSceneTests: XCTestCase {
  private func wait(_ seconds: TimeInterval) {
    let done = expectation(description: "wait \(seconds)s")
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.fulfill() }
    wait(for: [done], timeout: seconds + 5)
  }

  private func marker(_ text: String) {
    print("ULTEST \(ISO8601DateFormatter().string(from: Date())) \(text)")
  }

  private var latestLink: String? {
    guard let cls = NSClassFromString("UniLinksPlugin") as? NSObject.Type else { return nil }
    let shared = cls.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue()
    return (shared as? NSObject)?.value(forKey: "latestLink") as? String
  }

  private func deliver(_ url: String, file: StaticString = #filePath, line: UInt = #line) {
    let scene = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene }
    guard let scene, let delegate = scene.delegate else {
      XCTFail("No connected window scene", file: file, line: line)
      return
    }
    let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
    activity.webpageURL = URL(string: url)
    marker("deliver \(url)")
    delegate.scene?(scene, continue: activity)
    XCTAssertEqual(latestLink, url, "uni_links did not receive \(url)", file: file, line: line)
  }

  func testSharedLinksReachTheApp() {
    XCTAssertNotNil(NSClassFromString("UniLinksPlugin"), "uni_links plugin not linked")
    XCTAssertTrue(UIApplication.shared.delegate is FlutterAppDelegate)
    XCTAssertTrue(
      UIApplication.shared.connectedScenes.first?.delegate is FlutterSceneDelegate,
      "Scene delegate must be FlutterSceneDelegate (forwards links to plugins)")

    marker("app start, waiting for splash to finish")
    wait(25)
    marker("ready")

    deliver("https://filmytell.com/movie/37")
    wait(14)
    deliver("https://filmytell.com/series/9")
    wait(14)
    deliver("https://filmytell.in/short-film/34")
    wait(14)
    // The same link twice in a row: one details page only.
    deliver("https://www.filmytell.com/movie/31")
    deliver("https://www.filmytell.com/movie/31")
    wait(14)
    // Unknown content id: the details page shows the API message.
    deliver("https://filmytell.com/movie/999999")
    wait(14)
    // Not a content link: must be ignored (no navigation).
    deliver("https://filmytell.com/privacy-policy.html")
    wait(8)
    marker("done")
  }
}
