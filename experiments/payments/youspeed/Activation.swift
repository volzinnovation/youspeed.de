// No product lookup or transaction. Always check the original bundle before using test APIs.
import Foundation
import StoreKitTest

enum Activation {
    struct Unavailable: Error, CustomStringConvertible {
        let description: String
    }

    static func verify(_ session: SKTestSession) async throws {
        session.resetToDefaultState()
        session.disableDialogs = true
        // A reset can restore the SDK's default storefront. Verify our local override.
        session.storefront = "DEU"
        session.askToBuyEnabled = true
        try await Task.sleep(for: .milliseconds(150))
        let configured = session.storefront == "DEU"
        let on = session.askToBuyEnabled
        session.askToBuyEnabled = false
        try await Task.sleep(for: .milliseconds(150))
        let off = session.askToBuyEnabled

        let marker = SKTestFailures.Purchase.purchase(.productUnavailable)
        let initial = await session.simulatedError(forAPI: .purchase)
        try await session.setSimulatedError(marker, forAPI: .purchase)
        try await Task.sleep(for: .milliseconds(500))
        let observed = await session.simulatedError(forAPI: .purchase) == marker
        try await session.setSimulatedError(nil, forAPI: .purchase)
        try await Task.sleep(for: .milliseconds(250))
        let cleared = await session.simulatedError(forAPI: .purchase) == nil
        let silent = session.disableDialogs
        let empty = session.allTransactions().isEmpty
        guard configured, on, !off, initial == nil, observed, cleared, silent, empty else {
            throw Unavailable(description:
                "Original bundle DEU=\(configured) askOn=\(on) askOff=\(off) silent=\(silent) " +
                "initialNil=\(initial == nil) marker=\(observed) removed=\(observed && cleared) empty=\(empty)")
        }
    }
}
