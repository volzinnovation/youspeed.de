// For an isolated iOS 17+ test bundle with YouSpeed.storekit as a resource.
import StoreKit
import StoreKitTest
import XCTest

final class LocalSubscriptionTests: XCTestCase {
    func localSession() async throws -> SKTestSession {
        let bundle = Bundle(for: LocalSubscriptionTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "YouSpeed", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        try await Activation.verify(session)
        session.billingGracePeriodIsEnabled = true
        return session
    }

    func testLocalCancellationAndRefund() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        XCTAssertEqual(purchase.environment, .xcode)
        XCTAssertEqual(purchase.productID, Reports.sku)
        let id = try XCTUnwrap(UInt(exactly: purchase.id))
        func receipt() throws -> SKTestTransaction {
            try XCTUnwrap(session.allTransactions().first { $0.identifier == id })
        }
        let expiry = try XCTUnwrap(receipt().expirationDate)
        XCTAssertTrue(try receipt().autoRenewingEnabled)
        try session.disableAutoRenewForTransaction(identifier: id)
        XCTAssertFalse(try receipt().autoRenewingEnabled)
        XCTAssertEqual(try receipt().expirationDate, expiry)
        try session.refundTransaction(identifier: id)
        XCTAssertNotNil(try receipt().cancelDate)
    }

    func testLocalExpiry() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        XCTAssertEqual(purchase.environment, .xcode)
        try session.expireSubscription(productIdentifier: Reports.sku)
        let receipt = try XCTUnwrap(session.allTransactions().first {
            $0.productIdentifier == Reports.sku
        })
        XCTAssertLessThanOrEqual(try XCTUnwrap(receipt.expirationDate), Date())
    }
}
