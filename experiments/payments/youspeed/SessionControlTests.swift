// Local simulator diagnostic only. This test never submits a transaction.
import Foundation
import StoreKitTest
import XCTest

final class SessionControlTests: XCTestCase {
    func testErrorRoundTrip() async throws {
        let bundle = Bundle(for: SessionControlTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "YouSpeed", withExtension: "storekit"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let setting = #""_billingGracePeriodEnabled": "#
        guard source.components(separatedBy: setting + "true").count == 2 else {
            return XCTFail("Expected exactly one enabled grace field in the local fixture")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var observations: [String] = []
        var passed = true
        do {
            let original = try SKTestSession(contentsOf: url)
            defer { original.resetToDefaultState() }
            try await Activation.verify(original)
            observations.append("original=passed")
        } catch {
            observations.append("original=failed \(error)")
            passed = false
        }
        for enabled in [true, false] {
            let fixture = source.replacingOccurrences(of: setting + "true", with: setting + String(enabled))
            let local = folder.appendingPathComponent("grace-\(enabled).storekit")
            try fixture.write(to: local, atomically: true, encoding: .utf8)
            do {
                let (ok, line) = try await sample(local)
                observations.append("fixture=\(enabled) \(line)")
                passed = passed && ok
            } catch {
                observations.append("fixture=\(enabled) error=\(error)")
                passed = false
            }
        }
        let details = observations.joined(separator: " | ")
        print(details)
        XCTAssertTrue(passed, details)
    }

    private func sample(_ url: URL) async throws -> (Bool, String) {
        let session = try SKTestSession(contentsOf: url)
        defer { session.resetToDefaultState() }
        let loaded = session.billingGracePeriodIsEnabled
        session.resetToDefaultState()
        let reset = session.billingGracePeriodIsEnabled
        session.disableDialogs = true
        XCTAssertTrue(session.allTransactions().isEmpty)

        // The SDK says grace has no effect unless retry is enabled. No renewal is attempted.
        session.shouldEnterBillingRetryOnRenewal = true
        session.billingGracePeriodIsEnabled = true
        try await Task.sleep(for: .milliseconds(150))
        let retry = session.shouldEnterBillingRetryOnRenewal
        let on = session.billingGracePeriodIsEnabled
        session.billingGracePeriodIsEnabled = false
        try await Task.sleep(for: .milliseconds(150))
        let off = session.billingGracePeriodIsEnabled

        let initial = await session.simulatedError(forAPI: .purchase)
        let marker = SKTestFailures.Purchase.purchase(.productUnavailable)
        let properties = "init=\(loaded) reset=\(reset) retry=\(retry) on=\(on) off=\(off)"
        do {
            try await session.setSimulatedError(marker, forAPI: .purchase)
        } catch {
            return (false, "\(properties) marker write failed: \(error)")
        }
        var reads: [String] = []
        // Sample immediately, then after cumulative delays of 100, 500 and 2000 ms.
        for delay in [0, 100, 400, 1500] {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            let value = await session.simulatedError(forAPI: .purchase)
            reads.append(value == marker ? "marker" : value == nil ? "nil" : "other")
        }
        try await session.setSimulatedError(nil, forAPI: .purchase)
        try await Task.sleep(for: .milliseconds(250))
        let cleared = await session.simulatedError(forAPI: .purchase)
        let observed = reads.last == "marker"
        let clearStatus = !observed ? "inconclusive" : cleared == nil ? "cleared" : "failed"
        let empty = session.allTransactions().isEmpty
        let ok = retry && on && !off && initial == nil && observed && cleared == nil && empty
        return (ok, "\(properties) initialNil=\(initial == nil) reads=\(reads) clear=\(clearStatus) empty=\(empty)")
    }
}
