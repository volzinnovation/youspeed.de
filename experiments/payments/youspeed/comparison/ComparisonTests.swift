import StoreKitTest
import XCTest

private final class DuringRead: WeekReceipt {
    let base: any WeekReceipt
    var action: (() -> Void)?
    init(_ base: any WeekReceipt) { self.base = base }
    var hour: Int { base.hour }
    var notice: [String] { base.notice }
    var order: String { base.order }
    func stillCurrent() -> Bool { base.stillCurrent() }
    func verify(_ fields: [String]) -> [String]? {
        let reply = base.verify(fields)
        let change = action
        action = nil
        change?()
        return reply
    }
}

extension LocalSubscriptionTests {
    private func comparison(_ order: any WeekReceipt, _ sample: WeekSample) -> WeekScreen {
        let screen = WeekScreen(order, day: sample.anchor)
        for command in sample.commands {
            XCTAssertEqual(screen.edit(command), "ok")
        }
        XCTAssertEqual(screen.log(), sample.log)
        XCTAssertNil(screen.select())   // No consent, even with a valid order.
        screen.consent = true
        return screen
    }

    func testInterruptionDuringVerification() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let provider = DuringRead(try WeekOrder(purchase, session))
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(provider, sample)
        provider.action = { screen.consent = false }
        XCTAssertNil(screen.select())
        screen.consent = true
        let changes: [() -> Void] = [
            { screen.consent = false; screen.consent = true },
            { screen.path = "B"; screen.path = "A" },
            { screen.user = "user-2"; screen.user = "user-1"; screen.consent = true },
            { screen.day = weekSamples[1].anchor; screen.day = sample.anchor },
            { XCTAssertNil(screen.select()) },
            { XCTAssertEqual(screen.edit("clear-access"), "ok") }
        ]
        for change in changes {
            let waiting = try XCTUnwrap(screen.select())
            provider.action = change
            XCTAssertNil(screen.present(waiting))
            XCTAssertNil(screen.present(waiting))
            XCTAssertEqual(screen.present(try XCTUnwrap(screen.select())), sample.output)
        }
        let removing = try XCTUnwrap(screen.select())
        provider.action = {
            XCTAssertEqual(screen.edit("remove\t7"), "ok")
            XCTAssertEqual(screen.edit("remove\t8"), "ok")
        }
        XCTAssertNil(screen.present(removing))
        XCTAssertNotEqual(screen.log(), sample.log)
        XCTAssertEqual(screen.present(try XCTUnwrap(screen.select())), "insufficient")
    }

    func testExpiryInsideDisplay() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let order = try WeekOrder(purchase, session)
        let wrapper = DuringRead(order)
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(wrapper, sample)
        let queued = try XCTUnwrap(screen.select())
        var ended = false
        wrapper.action = {
            do {
                try session.expireSubscription(productIdentifier: Reports.sku)
                ended = true
            } catch { XCTFail("Could not simulate expiry") }
        }
        XCTAssertNil(screen.present(queued))
        XCTAssertTrue(ended)
        XCTAssertEqual(order.queries, 2)
        XCTAssertNil(screen.present(queued))
        XCTAssertNil(screen.select())
        XCTAssertTrue(screen.cachedStatus().hasPrefix("expired\t"))
        XCTAssertEqual(screen.log(), sample.log)
    }

    func testOrdinaryRenewalInsideDisplay() async throws {
        try await changeInsideDisplay(renew: true)
    }

    func testFirstOptOutInsideDisplay() async throws {
        try await changeInsideDisplay(renew: false)
    }

    func testUnobservedFirstResume() async throws {
        try await nextTermAfterSilence(alsoSecond: false)
    }

    func testUnobservedResumesAcrossTwoTerms() async throws {
        try await nextTermAfterSilence(alsoSecond: true)
    }

    func testUnobservedResumeThenNewOptOut() async throws {
        try await nextTermAfterSilence(alsoSecond: false, newOptOut: true)
    }

    func testThirdFromVerifiedMiddle() async throws {
        try await replaceProvider(failure: false, grace: false, stop: false)
    }

    func testThirdAfterRetryFromVerifiedMiddle() async throws {
        try await replaceProvider(failure: true, grace: false, stop: true)
    }

    func testThirdAfterGraceFromVerifiedMiddle() async throws {
        try await replaceProvider(failure: true, grace: true, stop: true)
    }

    private func replaceProvider(failure: Bool, grace: Bool, stop: Bool) async throws {
        let session = try await localSession()
        defer { session.clearTransactions(); session.resetToDefaultState() }
        session.shouldEnterBillingRetryOnRenewal = false
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let sample = try XCTUnwrap(weekSamples.first)
        func wait(_ provider: RetryOrder, _ phase: RetryOrder.Phase) async throws {
            for _ in 0..<40 {
                if await provider.observe() == phase { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Activation.Unavailable(description: "Missing middle or third payment \(phase)")
        }
        let checkpoint: RetryOrder.Middle
        let prior: WeekScreen.Ticket
        let second: UInt
        weak var previous: RetryOrder?
        do {
            let old = try RetryOrder(purchase, session)
            previous = old
            let screen = comparison(old, sample)
            try await wait(old, .original)
            XCTAssertNil(old.middle())
            try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
            try await wait(old, .renewed)
            second = try XCTUnwrap(session.allTransactions().first { $0.identifier != purchase.id }).identifier
            try session.disableAutoRenewForTransaction(identifier: second)
            XCTAssertNil(old.middle(), "A changed row must invalidate the observation")
            try await wait(old, .cancelled)
            prior = try XCTUnwrap(screen.select())
            XCTAssertNil(old.middle(), "Selection consumed the observation")
            try await wait(old, .cancelled)
            checkpoint = try XCTUnwrap(old.middle())
            XCTAssertNil(old.middle())
            XCTAssertEqual(screen.log(), sample.log)
        }
        XCTAssertNil(previous, "The checkpoint retained the old provider")
        let early = try await checkpoint.resume()
        XCTAssertNil(early)
        session.shouldEnterBillingRetryOnRenewal = failure
        session.billingGracePeriodIsEnabled = grace
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(session.shouldEnterBillingRetryOnRenewal, failure)
        XCTAssertEqual(session.billingGracePeriodIsEnabled, grace)
        try session.enableAutoRenewForTransaction(identifier: second)
        try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
        if failure {
            let stalled = try XCTUnwrap(session.allTransactions().first { $0.identifier == second })
            XCTAssertLessThanOrEqual(try XCTUnwrap(stalled.expirationDate), Date())
            XCTAssertEqual(session.allTransactions().count, 2)
            var confirmed = false
            for _ in 0..<40 {
                if let status = await purchase.subscriptionStatus,
                   case .verified(let tx) = status.transaction, case .verified(let info) = status.renewalInfo,
                   tx.environment == .xcode, tx.id == second, tx.originalID == purchase.id,
                   info.originalTransactionID == purchase.id, info.isInBillingRetry,
                   status.state == (grace ? .inGracePeriod : .inBillingRetryPeriod),
                   grace ? (info.gracePeriodExpirationDate ?? .distantPast) > Date()
                         : info.gracePeriodExpirationDate == nil {
                    confirmed = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(confirmed)
            let denied = try await checkpoint.resume()
            XCTAssertNil(denied, "This checkpoint cannot grant grace")
            try session.resolveIssueForTransaction(identifier: second)
        }
        for _ in 0..<40 {
            if session.allTransactions().count == 3 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let rows = session.allTransactions()
        XCTAssertEqual(rows.count, 3)
        let latest = try XCTUnwrap(rows.first { $0.identifier != purchase.id && $0.identifier != second })
        if stop { try session.disableAutoRenewForTransaction(identifier: latest.identifier) }
        let empty = try RetryOrder(purchase, session)
        let incomplete = await empty.observe()
        XCTAssertNil(incomplete, "An original purchase alone cannot identify the middle")
        var replacement: RetryOrder?
        for _ in 0..<40 {
            replacement = try await checkpoint.resume()
            if replacement != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let provider = try XCTUnwrap(replacement)
        let duplicate = try await checkpoint.resume()
        XCTAssertNil(duplicate)
        XCTAssertNil(provider.secondGraceEnd)
        let screen = comparison(provider, sample)
        XCTAssertNil(screen.select())
        XCTAssertNil(screen.present(prior))
        let phase: RetryOrder.Phase = stop ? .thirdCancelled : .third
        try await wait(provider, phase)
        let n = provider.notice
        let reply = try XCTUnwrap(provider.verify(["verify", "apple", n[1], n[2], n[3], n[4], n[5]]))
        let kinds = reply.dropFirst(6).reversed().map { $0.components(separatedBy: "|")[12] }
        XCTAssertEqual(kinds, ["purchased", "renewed", "cancelled", "verifiedNextTerm"] + (stop ? ["cancelled"] : []))
        try await wait(provider, phase)
        let fresh = try XCTUnwrap(screen.select())
        XCTAssertEqual(fresh.term, 4)
        XCTAssertTrue(screen.cachedStatus().hasPrefix(stop ? "cancelled\t" : "active\t"))
        try await wait(provider, phase)
        XCTAssertEqual(screen.present(fresh), sample.output)
        try await wait(provider, phase)
        let pending = try XCTUnwrap(screen.select())
        try await wait(provider, phase)
        try session.refundTransaction(identifier: latest.identifier)
        XCTAssertNil(screen.present(pending))
        let after = await provider.observe()
        XCTAssertNil(after)
        XCTAssertEqual(screen.log(), sample.log)
    }

    func testThirdOptOutBeforeFirstRead() async throws {
        try await nextTermAfterSilence(alsoSecond: true, newOptOut: true)
    }

    func testBothRecoveriesAlreadyCancelledAfterGrace() async throws {
        try await missedRetry(grants: [true, true], immediateStop: true)
    }

    func testBothRecoveriesAlreadyCancelledAfterRetry() async throws {
        try await missedRetry(grants: [false, false], immediateStop: true)
    }

    func testSilentResumeWithTwoGracePeriods() async throws {
        try await missedRetry(grants: [true, true])
    }

    func testSilentResumeWithNoGrace() async throws {
        try await missedRetry(grants: [false, false])
    }

    func testSilentResumeWithOnlyFirstGrace() async throws {
        try await missedRetry(grants: [true, false])
    }

    func testSilentResumeWithOnlySecondGrace() async throws {
        try await missedRetry(grants: [false, true])
    }

    // Skip both reactivation observations. Each failed renewal must
    // stand on its own evidence, including the absence of a new row.
    private func missedRetry(grants: [Bool], immediateStop: Bool = false) async throws {
        let session = try await localSession()
        defer { session.clearTransactions(); session.resetToDefaultState() }
        session.shouldEnterBillingRetryOnRenewal = true
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        var display = Date.distantPast
        let order = try RetryOrder(purchase, session, displayClock: { display })
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(order, sample)
        let n = order.notice
        let request = ["verify", "apple", n[1], n[2], n[3], n[4], n[5]]
        var response: [String]?
        var replay = SpeedClient { _ in response }
        var events = ["purchased"]
        var current = UInt(purchase.id)
        var ids: Set<UInt> = [current]
        func wait(_ phase: RetryOrder.Phase) async throws {
            for _ in 0..<40 {
                if await order.observe() == phase { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Activation.Unavailable(description: "Missing verified phase \(phase) after failed reactivation")
        }
        func checkHistory() throws {
            let rows = try XCTUnwrap(order.verify(request))
            XCTAssertEqual(rows.dropFirst(6).reversed().map { $0.components(separatedBy: "|")[12] }, events)
            response = rows
            XCTAssertEqual(replay.process(n), "ok")
        }

        try await wait(.original)
        XCTAssertNotNil(screen.select())
        for (i, grace) in grants.enumerated() {
            session.billingGracePeriodIsEnabled = grace
            try await Task.sleep(for: .milliseconds(i == 1 && grace ? 1200 : 200))
            XCTAssertTrue(session.shouldEnterBillingRetryOnRenewal)
            XCTAssertEqual(session.billingGracePeriodIsEnabled, grace)
            let off: RetryOrder.Phase = i == 0 ? .firstCancelled : .cancelled
            let failed: RetryOrder.Phase = i == 0 ? (grace ? .grace : .retry) : (grace ? .graceThird : .retryThird)
            let paid: RetryOrder.Phase = immediateStop
                ? (i == 0 ? .cancelled : .thirdCancelled) : (i == 0 ? .renewed : .third)
            if i == 0 || !immediateStop {
                try session.disableAutoRenewForTransaction(identifier: current)
                events.append("cancelled")
            }
            try await wait(off)
            let prior = try XCTUnwrap(screen.select())
            try await wait(off)
            try checkHistory()
            let cancelled = response
            try session.enableAutoRenewForTransaction(identifier: current)
            XCTAssertFalse(order.stillCurrent())
            try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
            try await wait(failed)
            let rows = session.allTransactions()
            XCTAssertEqual(Set(rows.map(\.identifier)), ids)
            let stalled = try XCTUnwrap(rows.first { $0.identifier == current })
            XCTAssertNil(stalled.cancelDate)
            XCTAssertLessThanOrEqual(try XCTUnwrap(stalled.expirationDate), Date())
            XCTAssertNil(screen.present(prior))
            XCTAssertTrue(screen.cachedStatus().hasPrefix(grace ? "grace\t" : "expired\t"))
            if grace { events.append("verifiedGrace") }
            try await wait(failed)
            try checkHistory()
            let deadline = i == 0 ? order.graceEnd : order.secondGraceEnd
            try await wait(failed)
            if grace {
                response = cancelled
                XCTAssertEqual(replay.process(n), "reject")
                let end = try XCTUnwrap(deadline)
                let ticket = try XCTUnwrap(screen.select())
                XCTAssertEqual(ticket.term, prior.term + 1)
                try await wait(failed)
                XCTAssertEqual(screen.present(ticket), sample.output)
                try await wait(failed)
                let pending = try XCTUnwrap(screen.select())
                try await wait(failed)
                display = end
                XCTAssertNil(screen.present(pending))
                XCTAssertTrue(screen.cachedStatus().hasPrefix("expired\t"))
                display = .distantPast
                let rewound = await order.observe()
                XCTAssertNil(rewound)
                XCTAssertNil(screen.select())
            } else {
                XCTAssertNil(deadline)
                XCTAssertEqual(response, cancelled)
                XCTAssertNil(screen.select())
            }
            XCTAssertEqual(screen.log(), sample.log)
            try session.resolveIssueForTransaction(identifier: current)
            // Wait only on the local transaction list. In the stop cases,
            // do not let the provider observe an active intermediate term.
            for _ in 0..<40 {
                if session.allTransactions().count > ids.count { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let next = Set(session.allTransactions().map(\.identifier))
            XCTAssertTrue(ids.isSubset(of: next))
            XCTAssertEqual(next.count, ids.count + 1)
            current = try XCTUnwrap(next.subtracting(ids).first)
            ids = next
            events.append(grace ? "renewed" : "verifiedNextTerm")
            if immediateStop {
                try session.disableAutoRenewForTransaction(identifier: current)
                events.append("cancelled")
            }
            try await wait(paid)
            try checkHistory()
            try await wait(paid)
            let fresh = try XCTUnwrap(screen.select())
            XCTAssertEqual(fresh.term, i == 0 ? 3 : (grace ? 5 : 4))
            XCTAssertTrue(screen.cachedStatus().hasPrefix(immediateStop ? "cancelled\t" : "active\t"))
            try await wait(paid)
            XCTAssertEqual(screen.present(fresh), sample.output)
        }
        if immediateStop {
            // In both directions a changed preference invalidates an
            // outstanding observation, without buying a fourth term.
            for enabled in [true, false] {
                let old: RetryOrder.Phase = enabled ? .thirdCancelled : .third
                let new: RetryOrder.Phase = enabled ? .third : .thirdCancelled
                try await wait(old)
                let stale = try XCTUnwrap(screen.select())
                try await wait(old)
                if enabled { try session.enableAutoRenewForTransaction(identifier: current) }
                else { try session.disableAutoRenewForTransaction(identifier: current) }
                XCTAssertFalse(order.stillCurrent())
                XCTAssertNil(screen.present(stale))
                let before = response
                events.append(enabled ? "autoRenewOn" : "cancelled")
                try await wait(new)
                try checkHistory()
                let verified = response
                response = before
                XCTAssertEqual(replay.process(n), "reject")
                response = verified
                try await wait(new)
                let selected = try XCTUnwrap(screen.select())
                XCTAssertEqual(selected.term, stale.term)
                XCTAssertEqual(Set(session.allTransactions().map(\.identifier)), ids)
                XCTAssertTrue(screen.cachedStatus().hasPrefix(enabled ? "active\t" : "cancelled\t"))
                try await wait(new)
                XCTAssertEqual(screen.present(selected), sample.output)
            }
        }
        let final: RetryOrder.Phase = immediateStop ? .thirdCancelled : .third
        try await wait(final)
        let last = try XCTUnwrap(screen.select())
        try await wait(final)
        try session.refundTransaction(identifier: current)
        XCTAssertNil(screen.present(last))
        XCTAssertEqual(screen.log(), sample.log)
    }

    // Do not call observe between enabling renewal and the next payment.
    // The local provider must not invent a preference notification.
    private func nextTermAfterSilence(alsoSecond: Bool, newOptOut: Bool = false) async throws {
        let session = try await localSession()
        defer { session.clearTransactions(); session.resetToDefaultState() }
        session.shouldEnterBillingRetryOnRenewal = false
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let order = try RetryOrder(purchase, session)
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(order, sample)
        func wait(_ phase: RetryOrder.Phase) async throws {
            for _ in 0..<40 {
                if await order.observe() == phase { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Activation.Unavailable(description: "Missing verified phase \(phase) after silence")
        }

        try await wait(.original)
        let first = try XCTUnwrap(screen.select())
        XCTAssertEqual(first.term, 1)
        var id = UInt(purchase.id)
        var seen: Set<UInt> = [id]
        var kinds = ["purchased"]
        let n = order.notice
        let request = ["verify", "apple", n[1], n[2], n[3], n[4], n[5]]
        var response: [String]?
        var replay = SpeedClient { _ in response }
        for i in 0..<(alsoSecond ? 2 : 1) {
            let off: RetryOrder.Phase = i == 0 ? .firstCancelled : .cancelled
            let stop = newOptOut && (i == 1 || !alsoSecond)
            let paid: RetryOrder.Phase = stop
                ? (i == 0 ? .cancelled : .thirdCancelled) : (i == 0 ? .renewed : .third)
            try session.disableAutoRenewForTransaction(identifier: id)
            try await wait(off)
            let ticket = try XCTUnwrap(screen.select())
            XCTAssertEqual(ticket.term, i == 0 ? 1 : 3)
            XCTAssertTrue(screen.cachedStatus().hasPrefix("cancelled\t"))
            try await wait(off)
            response = try XCTUnwrap(order.verify(request))
            XCTAssertEqual(replay.process(n), "ok")
            let before = response
            try await wait(off)
            try session.enableAutoRenewForTransaction(identifier: id)
            XCTAssertFalse(order.stillCurrent())
            XCTAssertEqual(session.allTransactions().count, i + 1)
            try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
            XCTAssertNil(screen.present(ticket))
            XCTAssertNil(screen.select())
            let rows = session.allTransactions()
            XCTAssertEqual(rows.count, i + 2)
            let additional = Set(rows.map(\.identifier)).subtracting(seen)
            XCTAssertEqual(additional.count, 1)
            id = try XCTUnwrap(additional.first)
            seen.insert(id)
            if stop {
                try session.disableAutoRenewForTransaction(identifier: id)
            }
            try await wait(paid)
            let verified = try XCTUnwrap(order.verify(request))
            kinds += ["cancelled", "verifiedNextTerm"]
            if stop { kinds.append("cancelled") }
            XCTAssertEqual(verified.dropFirst(6).reversed().map { $0.components(separatedBy: "|")[12] }, kinds)
            // An ordinary renewal after opt-out cannot stand in for the
            // independently confirmed next transaction after a missing update.
            response = verified.map { $0.replacingOccurrences(of: "|verifiedNextTerm|", with: "|renewed|") }
            XCTAssertEqual(replay.process(n), "reject")
            if i == 0 {
                for bad in ["|0|verifiedNextTerm|3", "|2|verifiedNextTerm|3", "|1|verifiedNextTerm|1"] {
                    response = verified.map { $0.replacingOccurrences(of: "|1|verifiedNextTerm|3", with: bad) }
                    XCTAssertEqual(replay.process(n), "reject")
                }
            }
            response = verified
            XCTAssertEqual(replay.process(n), "ok")
            response = before
            XCTAssertEqual(replay.process(n), "reject")
            try await wait(paid)
            let fresh = try XCTUnwrap(screen.select())
            XCTAssertEqual(fresh.term, i == 0 ? 3 : 4)
            XCTAssertTrue(screen.cachedStatus().hasPrefix(stop ? "cancelled\t" : "active\t"))
            XCTAssertNil(screen.present(ticket))
            try await wait(paid)
            XCTAssertEqual(screen.present(fresh), sample.output)
            XCTAssertEqual(screen.log(), sample.log)
        }
        try session.refundTransaction(identifier: id)
        XCTAssertFalse(order.stillCurrent())
        XCTAssertNil(screen.select())
        XCTAssertEqual(screen.log(), sample.log)
    }

    private func changeInsideDisplay(renew: Bool) async throws {
        let session = try await localSession()
        defer { session.clearTransactions(); session.resetToDefaultState() }
        session.shouldEnterBillingRetryOnRenewal = false
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let order = try RetryOrder(purchase, session)
        let wrapper = DuringRead(order)
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(wrapper, sample)
        func observe(_ phase: RetryOrder.Phase) async throws {
            for _ in 0..<40 {
                if await order.observe() == phase { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Activation.Unavailable(description: "Missing verified phase \(phase) after first-term change")
        }
        try await observe(.original)
        let queued = try XCTUnwrap(screen.select())
        try await observe(.original)
        var changed = false
        wrapper.action = {
            do {
                if renew {
                    try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
                } else {
                    try session.disableAutoRenewForTransaction(identifier: UInt(purchase.id))
                }
                changed = true
            } catch { XCTFail("Could not change the local first term") }
        }
        XCTAssertNil(screen.present(queued), "The original answer predates the change")
        XCTAssertTrue(changed)
        XCTAssertNil(screen.present(queued))
        XCTAssertNil(screen.select())
        XCTAssertEqual(session.allTransactions().count, renew ? 2 : 1)
        let phase: RetryOrder.Phase = renew ? .renewed : .firstCancelled
        try await observe(phase)
        let fresh = try XCTUnwrap(screen.select())
        XCTAssertEqual(fresh.term, renew ? 3 : queued.term)
        XCTAssertTrue(screen.cachedStatus().hasPrefix(renew ? "active\t" : "cancelled\t"))
        try await observe(phase)
        XCTAssertEqual(screen.present(fresh), sample.output)
        if !renew {
            try await observe(.firstCancelled)
            let off = try XCTUnwrap(screen.select())
            try await observe(.firstCancelled)
            try session.enableAutoRenewForTransaction(identifier: UInt(purchase.id))
            XCTAssertNil(screen.present(off))
            try await observe(.original)
            let resumed = try XCTUnwrap(screen.select())
            XCTAssertEqual(resumed.term, queued.term)
            try await observe(.original)
            XCTAssertEqual(screen.present(resumed), sample.output)
            try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
            try await observe(.renewed)
            let paid = try XCTUnwrap(screen.select())
            XCTAssertEqual(paid.term, 3)
            try await observe(.renewed)
            XCTAssertEqual(screen.present(paid), sample.output)
        }
        XCTAssertEqual(screen.log(), sample.log)
    }

    func testRefundDuringFirstSelection() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let order = try WeekOrder(purchase, session)
        let wrapper = DuringRead(order)
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(wrapper, sample)
        var refunded = false
        wrapper.action = {
            do {
                try session.refundTransaction(identifier: order.id)
                refunded = true
            } catch { XCTFail("The simulated refund failed") }
        }
        XCTAssertNil(screen.select())
        XCTAssertTrue(refunded)
        XCTAssertEqual(order.queries, 1)
        XCTAssertNil(screen.select())
        XCTAssertTrue(screen.cachedStatus().hasPrefix("refunded\t"))
        XCTAssertEqual(screen.log(), sample.log)
    }

    func testRetryWithGrace() async throws { try await failedRenewal(grace: true) }
    func testRetryWithoutGrace() async throws { try await failedRenewal(grace: false) }
    func testGraceEndsBeforeDisplay() async throws { try await failedRenewal(grace: true, reachEnd: true) }

    func testStopRenewingAfterRecovery() async throws {
        try await failedRenewal(grace: true, turnOffRenewal: true)
    }

    func testRebuildAfterRecovery() async throws {
        try await failedRenewal(grace: true, turnOffRenewal: true, rebuild: true)
    }

    func testResumeRenewalAfterRecovery() async throws {
        try await failedRenewal(grace: false, turnOffRenewal: true, resume: true)
    }

    func testRenewAfterResuming() async throws {
        try await failedRenewal(grace: true, reachEnd: true, turnOffRenewal: true, resume: true, third: true)
    }

    func testRetryAfterRecovery() async throws {
        try await failedRenewal(grace: true, third: true, retryThird: true)
    }

    func testSecondGraceAfterRecovery() async throws {
        try await failedRenewal(grace: true, reachEnd: true, third: true, retryThird: true, secondGrace: true)
    }

    func testRebuildAfterSecondGrace() async throws {
        try await failedRenewal(grace: true, reachEnd: true, rebuild: true,
                                third: true, retryThird: true, secondGrace: true)
    }

    func testRefundDuringThirdTermCheck() async throws {
        try await failedRenewal(grace: true, reachEnd: true, third: true, retryThird: true,
                                secondGrace: true, refundDuringRead: true)
    }

    private func failedRenewal(grace: Bool, reachEnd: Bool = false, turnOffRenewal: Bool = false,
                               rebuild: Bool = false, resume: Bool = false, third: Bool = false,
                               retryThird: Bool = false, secondGrace: Bool = false,
                               refundDuringRead: Bool = false) async throws {
        let session = try await localSession()
        defer { session.clearTransactions(); session.resetToDefaultState() }
        session.shouldEnterBillingRetryOnRenewal = true
        session.billingGracePeriodIsEnabled = grace
        try await Task.sleep(for: .milliseconds(200))
        guard session.shouldEnterBillingRetryOnRenewal, session.billingGracePeriodIsEnabled == grace else {
            throw Activation.Unavailable(description: "Retry controls did not round-trip")
        }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        // Only the local diary clock moves. StoreKitTest keeps its own time.
        var display = Date.distantPast
        let provider = try RetryOrder(purchase, session, displayClock: { display })
        let simple = try WeekOrder(purchase, session)
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(provider, sample)
        let control = comparison(simple, sample)
        let crossFailure = comparison(provider, sample)
        let crossRecovery = comparison(provider, sample)
        let crossGrace = comparison(provider, sample)
        var graceTicket: WeekScreen.Ticket?
        func waitFor(_ phase: RetryOrder.Phase) async throws {
            for _ in 0..<40 {
                if await provider.observe() == phase { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Activation.Unavailable(description: "Missing verified Xcode state \(phase)")
        }
        XCTAssertNil(screen.select())
        try await waitFor(.original)
        let pending = try XCTUnwrap(screen.select())
        XCTAssertNil(screen.present(pending))   // One observation cannot authorize a second read.
        try await waitFor(.original)
        let before = try XCTUnwrap(screen.select())
        try await waitFor(.original)
        let onFailure = try XCTUnwrap(crossFailure.select())
        try await waitFor(.original)
        let onRecovery = try XCTUnwrap(crossRecovery.select())
        let old = try XCTUnwrap(control.select())
        try await waitFor(.original)
        try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
        XCTAssertNil(screen.present(before))    // The local term ended after verification.

        let failed: RetryOrder.Phase = grace ? .grace : .retry
        try await waitFor(failed)
        let stalled = try XCTUnwrap(session.allTransactions().first)
        XCTAssertEqual(stalled.identifier, simple.id)
        // Xcode has returned both issue flag values during a verified billing
        // retry. Require the expired, unrevoked row and the verified phase.
        XCTAssertNil(stalled.cancelDate)
        XCTAssertLessThanOrEqual(try XCTUnwrap(stalled.expirationDate), Date())
        XCTAssertNil(control.present(old))
        XCTAssertTrue(control.cachedStatus().hasPrefix("expired\t"))
        XCTAssertNil(crossFailure.present(onFailure))  // A fresh grace result cannot reuse an old ticket.
        try await waitFor(failed)
        let during = screen.select()
        XCTAssertTrue(screen.cachedStatus().hasPrefix(grace ? "grace\t" : "expired\t"))
        if grace {
            let request = try XCTUnwrap(during)
            try await waitFor(failed)
            XCTAssertEqual(screen.present(request), sample.output)
            try await waitFor(.grace)
            graceTicket = try XCTUnwrap(crossGrace.select())
            if reachEnd {
                let end = try XCTUnwrap(provider.graceEnd)
                display = end.addingTimeInterval(-0.001)
                try await waitFor(.grace)
                let justBefore = try XCTUnwrap(screen.select())
                try await waitFor(.grace)
                XCTAssertEqual(screen.present(justBefore), sample.output)
                try await waitFor(.grace)
                let inFlight = try XCTUnwrap(screen.select())
                try await waitFor(.grace)
                display = end
                XCTAssertNil(screen.present(inFlight))
                XCTAssertTrue(screen.cachedStatus().hasPrefix("expired\t"))
                XCTAssertEqual(screen.log(), sample.log)
                // Rolling the display clock back must not restore a spent
                // grace interval, even with another verified grace read.
                display = end.addingTimeInterval(-1)
                let rewound = await provider.observe()
                XCTAssertNil(rewound)
                XCTAssertNil(screen.select())
                XCTAssertTrue(crossGrace.cachedStatus().hasPrefix("expired\t"))
                XCTAssertEqual(screen.log(), sample.log)
            }
        } else {
            XCTAssertNil(during)
        }
        // Retain only the original transaction and the local test session.
        // A new provider cannot infer whether grace has already been spent.
        func checkNewProvider(_ expected: RetryOrder.Phase?, old: WeekScreen.Ticket) async throws {
            let fresh = try RetryOrder(purchase, session)
            let newScreen = comparison(fresh, sample)
            XCTAssertNil(newScreen.select())
            let observed = await fresh.observe()
            XCTAssertEqual(observed, expected)
            XCTAssertNil(fresh.graceEnd)
            XCTAssertNil(newScreen.present(old))
            if let expected {
                let ticket = try XCTUnwrap(newScreen.select())
                XCTAssertEqual(ticket.term, old.term)
                XCTAssertTrue(newScreen.cachedStatus().hasPrefix(expected == .cancelled ? "cancelled\t" : "active\t"))
                let repeated = await fresh.observe()
                XCTAssertEqual(repeated, expected)
                XCTAssertEqual(newScreen.present(ticket), sample.output)
            } else {
                XCTAssertNil(newScreen.select())
            }
            XCTAssertEqual(newScreen.log(), sample.log)
        }
        if rebuild { try await checkNewProvider(nil, old: before) }
        XCTAssertEqual(screen.log(), sample.log)
        try session.resolveIssueForTransaction(identifier: simple.id)
        try await waitFor(.renewed)
        XCTAssertEqual(session.allTransactions().count, 2)
        XCTAssertNil(control.select())    // The single-term control cannot reconcile a second row.
        XCTAssertNil(crossRecovery.present(onRecovery))
        if let graceTicket {
            try await waitFor(.renewed)
            XCTAssertNil(crossGrace.present(graceTicket))
            XCTAssertTrue(crossGrace.cachedStatus().hasPrefix("active\t"))
        }
        try await waitFor(.renewed)
        let recovered = try XCTUnwrap(screen.select())
        try await waitFor(.renewed)
        XCTAssertEqual(screen.present(recovered), sample.output)
        XCTAssertTrue(screen.cachedStatus().hasPrefix("active\t"))
        try await waitFor(.renewed)
        var ticket = try XCTUnwrap(screen.select())
        try await waitFor(.renewed)
        let renewed = try XCTUnwrap(session.allTransactions().first { $0.identifier != simple.id })
        if rebuild { try await checkNewProvider(.renewed, old: ticket) }
        var saved: [String]?
        var replay = SpeedClient { _ in saved }
        func remember() throws {
            let n = provider.notice
            saved = try XCTUnwrap(provider.verify(["verify", "apple", n[1], n[2], n[3], n[4], n[5]]))
            XCTAssertEqual(replay.process(n), "ok")
        }
        if resume {
            try remember()
            try await waitFor(.renewed)
        }
        let earlier = saved
        if turnOffRenewal {
            let other = comparison(provider, sample)
            let sameTerm = try XCTUnwrap(other.select())
            try await waitFor(.renewed)
            try session.disableAutoRenewForTransaction(identifier: renewed.identifier)
            XCTAssertNil(screen.present(ticket))  // Stale renewal preference.
            try await waitFor(.cancelled)
            XCTAssertEqual(other.present(sameTerm), sample.output)
            XCTAssertTrue(other.cachedStatus().hasPrefix("cancelled\t"))
            try await waitFor(.cancelled)
            ticket = try XCTUnwrap(screen.select())
            XCTAssertEqual(ticket.term, sameTerm.term)
            XCTAssertTrue(screen.cachedStatus().hasPrefix("cancelled\t"))
            try await waitFor(.cancelled)
            if rebuild { try await checkNewProvider(.cancelled, old: ticket) }
            if resume {
                try remember()
                let off = saved
                saved = earlier
                XCTAssertEqual(replay.process(provider.notice), "reject")
                try await waitFor(.cancelled)
                try session.enableAutoRenewForTransaction(identifier: renewed.identifier)
                XCTAssertNil(screen.present(ticket))  // Stale opt-out.
                try await waitFor(.renewed)
                try remember()
                XCTAssertEqual(saved?.count, try XCTUnwrap(off).count + 1)
                saved = earlier
                XCTAssertEqual(replay.process(provider.notice), "reject")
                saved = off
                XCTAssertEqual(replay.process(provider.notice), "reject")
                try await waitFor(.renewed)
                ticket = try XCTUnwrap(screen.select())
                XCTAssertEqual(ticket.term, sameTerm.term)
                XCTAssertTrue(screen.cachedStatus().hasPrefix("active\t"))
                try await waitFor(.renewed)
                XCTAssertEqual(screen.present(ticket), sample.output)
                XCTAssertEqual(session.allTransactions().count, 2)
                try await waitFor(.renewed)
                ticket = try XCTUnwrap(screen.select())
                try await waitFor(.renewed)
            }
        }
        var refund = renewed.identifier
        var reopened: RetryOrder?
        var transferred: (WeekScreen, WeekScreen.Ticket)?
        if third {
            let other = comparison(provider, sample)
            let prior = try XCTUnwrap(other.select())
            try await waitFor(.renewed)
            let previousGrace = provider.graceEnd
            session.shouldEnterBillingRetryOnRenewal = retryThird
            if retryThird { session.billingGracePeriodIsEnabled = secondGrace }
            // Keep the two Xcode grace deadlines distinct even at second resolution.
            try await Task.sleep(for: .milliseconds(secondGrace ? 1200 : 200))
            XCTAssertEqual(session.shouldEnterBillingRetryOnRenewal, retryThird)
            if retryThird { XCTAssertEqual(session.billingGracePeriodIsEnabled, secondGrace) }
            try session.forceRenewalOfSubscription(productIdentifier: Reports.sku)
            XCTAssertNil(screen.present(ticket))  // The earlier proof no longer matches the live rows.
            if retryThird {
                try await waitFor(secondGrace ? .graceThird : .retryThird)
                XCTAssertEqual(session.allTransactions().count, 2)
                XCTAssertNotNil(previousGrace)
                XCTAssertEqual(provider.graceEnd, previousGrace)
                if secondGrace {
                    let end = try XCTUnwrap(provider.secondGraceEnd)
                    XCTAssertGreaterThan(end, try XCTUnwrap(previousGrace))
                    let selection = try XCTUnwrap(screen.select())
                    XCTAssertGreaterThan(selection.term, ticket.term)
                    XCTAssertTrue(screen.cachedStatus().hasPrefix("grace\t"))
                    display = end.addingTimeInterval(-0.001)
                    try await waitFor(.graceThird)
                    XCTAssertEqual(screen.present(selection), sample.output)
                    try await waitFor(.graceThird)
                    let pending = try XCTUnwrap(screen.select())
                    try await waitFor(.graceThird)
                    XCTAssertNil(try provider.reopenAfterBothDeadlines())
                    display = end
                    XCTAssertNil(screen.present(pending))
                    display = end.addingTimeInterval(-1)
                    let rewind = await provider.observe()
                    XCTAssertNil(rewind)
                    if rebuild {
                        let restored = try XCTUnwrap(provider.reopenAfterBothDeadlines())
                        reopened = restored
                        XCTAssertEqual(restored.graceEnd, previousGrace)
                        XCTAssertEqual(restored.secondGraceEnd, end)
                        XCTAssertEqual(restored.hour, 4)
                        let inactive = comparison(restored, sample)
                        XCTAssertNil(inactive.present(pending))
                        let stillClosed = await restored.observe()
                        XCTAssertNil(stillClosed)
                        XCTAssertNil(inactive.select())
                        XCTAssertEqual(inactive.log(), sample.log)
                    }
                } else {
                    XCTAssertNil(provider.secondGraceEnd)
                    XCTAssertNil(screen.select())
                    try await waitFor(.retryThird)
                }
                XCTAssertNil(screen.select())
                XCTAssertTrue(screen.cachedStatus().hasPrefix("expired\t"))
                XCTAssertEqual(screen.log(), sample.log)
                try await checkNewProvider(nil, old: prior)
                try session.resolveIssueForTransaction(identifier: renewed.identifier)
            }
            try await waitFor(.third)
            XCTAssertNil(other.present(prior))   // Fresh proof, but the wrong term.
            let rows = session.allTransactions()
            XCTAssertEqual(rows.count, 3)
            refund = try XCTUnwrap(rows.first { $0.identifier != renewed.identifier && $0.identifier != simple.id }).identifier
            try await checkNewProvider(nil, old: prior)  // No verified middle term.
            try await waitFor(.third)
            let active = try XCTUnwrap(screen.select())
            XCTAssertGreaterThan(active.term, ticket.term)
            if rebuild && secondGrace {
                let restored = try XCTUnwrap(reopened)
                let fresh = comparison(restored, sample)
                XCTAssertNil(fresh.select())
                let thirdPhase = await restored.observe()
                XCTAssertEqual(thirdPhase, .third)
                XCTAssertNil(fresh.present(active))
                let selected = try XCTUnwrap(fresh.select())
                XCTAssertEqual(selected.term, active.term)
                let again = await restored.observe()
                XCTAssertEqual(again, .third)
                // Both screens have pending tickets for the same verified term.
                // Reject the other ticket without spending this screen's proof.
                XCTAssertNil(fresh.present(active))
                XCTAssertEqual(fresh.present(selected), sample.output)
                // Compare every history field, including the two expired grace rows.
                let n = provider.notice
                let fields = ["verify", "apple", n[1], n[2], n[3], n[4], n[5]]
                try await waitFor(.third)
                let originalHistory = try XCTUnwrap(provider.verify(fields))
                XCTAssertEqual(originalHistory.count, 11)
                let refreshed = await restored.observe()
                XCTAssertEqual(refreshed, .third)
                XCTAssertEqual(restored.verify(fields), originalHistory)
                XCTAssertNil(restored.verify(fields))
                let selecting = await restored.observe()
                XCTAssertEqual(selecting, .third)
                transferred = (fresh, try XCTUnwrap(fresh.select()))
                let prepared = await restored.observe()
                XCTAssertEqual(prepared, .third)
            }
            try await waitFor(.third)
            XCTAssertEqual(screen.present(active), sample.output)
            try await waitFor(.third)
            ticket = try XCTUnwrap(screen.select())
            try await waitFor(.third)
        }
        if refundDuringRead {
            let interrupted = DuringRead(provider)
            let other = comparison(interrupted, sample)
            let queued = try XCTUnwrap(other.select())
            try await waitFor(.third)
            var refunded = false
            interrupted.action = {
                do {
                    try session.refundTransaction(identifier: refund)
                    refunded = true
                } catch { XCTFail("The simulated refund failed") }
            }
            XCTAssertNil(other.present(queued), "A verified reply outlived its transaction")
            XCTAssertTrue(refunded)
            XCTAssertNil(other.present(queued))
            XCTAssertEqual(other.log(), sample.log)
        } else {
            try session.refundTransaction(identifier: refund)
        }
        if rebuild && secondGrace {
            let (fresh, selection) = try XCTUnwrap(transferred)
            XCTAssertNil(fresh.present(selection))
            let revoked = await reopened?.observe()
            XCTAssertNil(revoked)
            XCTAssertNil(fresh.select())
            XCTAssertEqual(fresh.log(), sample.log)
        }
        XCTAssertNil(screen.present(ticket))
        let postRefund = await provider.observe()
        XCTAssertNil(postRefund)
        if rebuild { try await checkNewProvider(nil, old: ticket) }
        XCTAssertNil(screen.select())
        // A cached value is never proof of current access.
        XCTAssertTrue(screen.cachedStatus().hasPrefix(turnOffRenewal && !resume ? "cancelled\t" : "active\t"))
        XCTAssertEqual(screen.log(), sample.log)
    }

    func testWeeksAndRefund() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let order = try WeekOrder(purchase, session)
        XCTAssertEqual(weekSamples.count, 3)
        for sample in weekSamples {
            let screen = comparison(order, sample)
            let previous = order.queries
            let ticket = try XCTUnwrap(screen.select())
            XCTAssertEqual(screen.present(ticket), sample.output)
            XCTAssertNil(screen.present(ticket))
            XCTAssertEqual(order.queries, previous + 2)
            let other = comparison(order, sample)
            let old = try XCTUnwrap(screen.select())
            let new = try XCTUnwrap(screen.select())
            XCTAssertNil(other.present(new))
            XCTAssertNil(screen.present(old))
            XCTAssertEqual(screen.present(new), sample.output)
        }
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(order, sample)
        let selected = try XCTUnwrap(screen.select())
        screen.consent = false
        screen.consent = true
        XCTAssertNil(screen.present(selected))
        let user = try XCTUnwrap(screen.select())
        screen.user = "user-2"
        XCTAssertTrue(screen.cachedStatus().hasPrefix("free\t"))
        screen.consent = true
        XCTAssertNil(screen.select())
        screen.user = "user-1"
        XCTAssertNil(screen.present(user))
        XCTAssertNil(screen.select())
        screen.consent = true
        let moved = try XCTUnwrap(screen.select())
        screen.path = "B"
        screen.path = "A"
        XCTAssertNil(screen.present(moved))
        let next = try XCTUnwrap(screen.select())
        screen.day = weekSamples[1].anchor
        screen.day = sample.anchor
        XCTAssertNil(screen.present(next))
        let saved = try XCTUnwrap(screen.select())
        XCTAssertEqual(screen.edit("remove\t7"), "ok")
        XCTAssertEqual(screen.edit("remove\t8"), "ok")
        XCTAssertNil(screen.present(saved))
        XCTAssertEqual(screen.present(try XCTUnwrap(screen.select())), "insufficient")
        for index in [6, 7] {
            XCTAssertEqual(screen.edit(sample.commands[index]), "ok")
        }
        let cleared = try XCTUnwrap(screen.select())
        XCTAssertEqual(screen.edit("clear-access"), "ok")
        XCTAssertNil(screen.present(cleared))
        XCTAssertTrue(screen.cachedStatus().hasPrefix("free\t"))
        try session.disableAutoRenewForTransaction(identifier: order.id)
        let valid = try XCTUnwrap(screen.select())
        XCTAssertTrue(screen.cachedStatus().hasPrefix("cancelled\t"))
        XCTAssertEqual(screen.present(valid), sample.output)
        let pending = try XCTUnwrap(screen.select())
        let before = screen.cachedStatus()
        try session.refundTransaction(identifier: order.id)
        XCTAssertEqual(screen.cachedStatus(), before)
        XCTAssertNil(screen.present(pending))
        XCTAssertTrue(screen.cachedStatus().hasPrefix("refunded\t"))
        XCTAssertNil(screen.select())
        XCTAssertEqual(screen.log(), sample.log)
        XCTAssertTrue(screen.cachedStatus().hasSuffix("warnings,maps,trip-log"))
    }

    func testWeeksAndExpiry() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let order = try WeekOrder(purchase, session)
        let sample = try XCTUnwrap(weekSamples.last)
        let screen = comparison(order, sample)
        let waiting = try XCTUnwrap(screen.select())
        try session.expireSubscription(productIdentifier: Reports.sku)
        XCTAssertTrue(screen.cachedStatus().hasPrefix("active\t"))
        XCTAssertNil(screen.present(waiting))
        XCTAssertTrue(screen.cachedStatus().hasPrefix("expired\t"))
        XCTAssertNil(screen.select())
        XCTAssertEqual(screen.log(), sample.log)
        XCTAssertTrue(screen.cachedStatus().hasSuffix("warnings,maps,trip-log"))
    }

    func testWeeksAndMissingReceipt() async throws {
        let session = try await localSession()
        defer { session.clearTransactions() }
        let purchase = try await session.buyProduct(identifier: Reports.sku)
        let order = try WeekOrder(purchase, session)
        let sample = try XCTUnwrap(weekSamples.first)
        let screen = comparison(order, sample)
        let waiting = try XCTUnwrap(screen.select())
        session.clearTransactions()
        XCTAssertTrue(screen.cachedStatus().hasPrefix("active\t"))
        XCTAssertNil(screen.present(waiting))
        XCTAssertNil(screen.select())
        XCTAssertEqual(screen.log(), sample.log)
    }
}
