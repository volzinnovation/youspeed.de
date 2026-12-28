import Foundation
import StoreKit
import StoreKitTest

// Serial Xcode exercise. The original WeekOrder models a single term.
// Track up to three paid terms and each term's observed preference changes.
final class RetryOrder: WeekReceipt {
    enum Phase: Int { case original, retry, grace, renewed, cancelled, retryThird, graceThird, third, firstCancelled, thirdCancelled }

    private let session: SKTestSession
    private let original: StoreKit.Transaction
    private let first: WeekOrder
    private var phase: Phase?
    private var renewal: UInt64?
    private var third: UInt64?
    private var firstPreferences: [String] = []
    private var preferences: [String] = []
    private var thirdPreferences: [String] = []
    private(set) var graceEnd: Date?
    private(set) var secondGraceEnd: Date?
    private let displayClock: () -> Date
    private var graceClosed = false
    private var secondClosed = false
    private var readyUntil: Date?

    var order: String { first.order }
    var notice: [String] { first.notice }
    // The local clock can shorten access, never extend the Xcode deadline.
    // Once observed, crossing it also expires the diary's cached grant.
    private func closedGrace() -> Bool {
        if phase == .grace, let end = graceEnd, max(Date(), displayClock()) >= end {
            graceClosed = true
        }
        if phase == .graceThird, let end = secondGraceEnd, max(Date(), displayClock()) >= end {
            secondClosed = true
        }
        return (phase == .grace && graceClosed) || (phase == .graceThird && secondClosed)
    }

    private var recoveryHour: Int { graceClosed ? 2 : 1 }
    var hour: Int {
        _ = closedGrace()
        if phase == .original || phase == .firstCancelled { return 0 }
        if phase == .retryThird || phase == .graceThird || third != nil { return secondClosed ? 4 : 3 }
        return recoveryHour
    }

    init(_ purchase: StoreKit.Transaction, _ session: SKTestSession,
         displayClock: @escaping () -> Date = { Date() }) throws {
        first = try WeekOrder(purchase, session)
        self.displayClock = displayClock
        self.original = purchase
        self.session = session
    }

    // A verified second term can witness the middle of a later three-row
    // history. This checkpoint carries no screen, consent or ready reply.
    // The local session must outlive the old provider. Serial test use only.
    final class Middle {
        private var make: (() throws -> RetryOrder)?
        private var checking = false

        fileprivate init(_ make: @escaping () throws -> RetryOrder) {
            self.make = make
        }

        func resume() async throws -> RetryOrder? {
            guard !checking, let make else { return nil }
            checking = true
            defer { checking = false }
            let candidate = try make()
            guard candidate.session.allTransactions().count == 3,
                  let phase = await candidate.observe(),
                  phase == .third || phase == .thirdCancelled else { return nil }
            // A successful handover uses this checkpoint once. Even that
            // provider needs a new observation before its first selection.
            candidate.readyUntil = nil
            self.make = nil
            return candidate
        }
    }

    func middle() -> Middle? {
        let now = Date()
        guard let phase, phase == .renewed || phase == .cancelled,
              let renewal, renewal != original.id, third == nil,
              let until = readyUntil, until > now, matches(phase, renewal, now) else { return nil }
        readyUntil = nil
        return Middle { [original, session, firstPreferences, preferences, graceEnd, graceClosed] in
            let next = try RetryOrder(original, session)
            next.phase = phase
            next.renewal = renewal
            next.firstPreferences = firstPreferences
            next.preferences = preferences
            next.graceEnd = graceEnd
            next.graceClosed = graceClosed
            return next
        }
    }

    // Same-session handover only. Retain the two verified term IDs and the
    // expired grace history. Never copy a ready observation or a paid grant.
    func reopenAfterBothDeadlines() throws -> RetryOrder? {
        guard phase == .graceThird, closedGrace(), graceClosed, secondClosed,
              let graceEnd, let secondGraceEnd, graceEnd < secondGraceEnd,
              let renewal, renewal != original.id, third == nil,
              matches(.graceThird, renewal, Date()) else { return nil }
        let next = try RetryOrder(original, session, displayClock: displayClock)
        next.phase = .graceThird
        next.renewal = renewal
        next.graceEnd = graceEnd
        next.secondGraceEnd = secondGraceEnd
        next.graceClosed = true
        next.secondClosed = true
        next.preferences = preferences
        next.firstPreferences = firstPreferences
        return next
    }

    // Only the verified pair for this particular Xcode transaction chain
    // can supply the billing status. Neither an expired row nor its issue
    // flag distinguishes a grace period from a retry without access.
    func observe() async -> Phase? {
        readyUntil = nil
        _ = closedGrace()
        guard let status = await original.subscriptionStatus,
              case .verified(let tx) = status.transaction, case .verified(let info) = status.renewalInfo,
              tx.environment == .xcode, tx.appBundleID == original.appBundleID,
              tx.productID == Reports.sku, tx.productType == .autoRenewable,
              tx.originalID == original.id, info.originalTransactionID == original.id,
              info.currentProductID == Reports.sku,
              tx.revocationDate == nil, let end = tx.expirationDate else { return nil }

        let now = Date()
        let next: Phase
        let validUntil: Date
        if status.state == .subscribed && !info.isInBillingRetry && info.gracePeriodExpirationDate == nil {
            if tx.id == original.id {
                next = info.willAutoRenew ? .original : .firstCancelled
            } else if let renewal, tx.id != renewal {
                guard third == nil || third == tx.id else { return nil }
                next = info.willAutoRenew ? .third : .thirdCancelled
            } else {
                next = info.willAutoRenew ? .renewed : .cancelled
            }
            guard end > now else { return nil }
            validUntil = end
        } else if (tx.id == original.id || tx.id == renewal) && end <= now
                    && info.isInBillingRetry && info.willAutoRenew {
            if status.state == .inGracePeriod, let grace = info.gracePeriodExpirationDate, grace > now {
                next = tx.id == original.id ? .grace : .graceThird
                validUntil = grace
            } else if status.state == .inBillingRetryPeriod && info.gracePeriodExpirationDate == nil {
                next = tx.id == original.id ? .retry : .retryThird
                validUntil = .distantFuture  // A denial only.
            } else { return nil }
        } else { return nil }

        // A fresh provider can establish a second paid term from the verified
        // status and both local rows. Never reconstruct a missing grace clock
        // or infer that the first renewal must have failed.
        switch (phase, next) {
        case (nil,.firstCancelled), (.original,.firstCancelled), (.firstCancelled,.firstCancelled),
             (.firstCancelled,.original), (.original,.renewed), (.original,.cancelled): break
        case (.renewed,.graceThird), (.graceThird,.graceThird), (.graceThird,.third): break
        case (.renewed,.retryThird), (.retryThird,.retryThird), (.retryThird,.third): break
        // No preference observation was delivered before the next attempt.
        // Require the verified transaction and the exact local rows below.
        case (.firstCancelled,.retry), (.firstCancelled,.grace),
             (.cancelled,.retryThird), (.cancelled,.graceThird): break
        case (.firstCancelled,.renewed), (.firstCancelled,.cancelled), (.cancelled,.third): break
        // The next payment may already have renewal switched off before
        // its first read, even after resolution of a failed renewal.
        case (.grace,.cancelled), (.retry,.cancelled): break
        case (.renewed,.thirdCancelled), (.cancelled,.thirdCancelled),
             (.graceThird,.thirdCancelled), (.retryThird,.thirdCancelled): break
        case (.renewed,.third), (.third,.third), (.third,.thirdCancelled),
             (.thirdCancelled,.third), (.thirdCancelled,.thirdCancelled): break
        case (nil,.renewed), (nil,.cancelled): break
        case (nil,.original), (.original,.original), (.original,.retry), (.original,.grace),
             (.retry,.retry), (.grace,.grace), (.grace,.renewed), (.retry,.renewed),
             (.renewed,.renewed), (.renewed,.cancelled), (.cancelled,.cancelled), (.cancelled,.renewed): break
        default: return nil
        }
        let newID = [.renewed, .cancelled, .retryThird, .graceThird, .third, .thirdCancelled].contains(next) ? tx.id : nil
        guard matches(next, newID, now) else { return nil }
        if next == .grace {
            guard graceEnd == nil || graceEnd == validUntil else { return nil }
            graceEnd = validUntil
        } else if next == .graceThird {
            // A second grace must come from the second verified transaction.
            guard secondGraceEnd == nil || secondGraceEnd == validUntil else { return nil }
            secondGraceEnd = validUntil
        }
        // Preserve earlier observations. A shorter active history is a replay,
        // even if its final preference agrees with the current one.
        if next == .firstCancelled && phase != .firstCancelled { firstPreferences.append("cancelled") }
        if next == .original && phase == .firstCancelled { firstPreferences.append("autoRenewOn") }
        if next == .cancelled && phase != .cancelled { preferences.append("cancelled") }
        if next == .renewed && phase == .cancelled { preferences.append("autoRenewOn") }
        if next == .thirdCancelled && phase != .thirdCancelled { thirdPreferences.append("cancelled") }
        if next == .third && phase == .thirdCancelled { thirdPreferences.append("autoRenewOn") }
        phase = next
        if next == .third || next == .thirdCancelled { third = newID } else { renewal = newID }
        if closedGrace() { return nil }
        readyUntil = validUntil
        return next
    }

    private func matches(_ state: Phase, _ newID: UInt64?, _ now: Date) -> Bool {
        let rows = session.allTransactions()
        let wanted = Set([original.id, renewal, newID].compactMap { $0 })
        if (state == .third || state == .thirdCancelled) && wanted.count != 3 { return false }
        guard rows.count == wanted.count, Set(rows.map { UInt64($0.identifier) }) == wanted else { return false }
        return rows.allSatisfy { row in
            guard row.originalTransactionIdentifier == original.id, row.productIdentifier == Reports.sku,
                  row.cancelDate == nil, let end = row.expirationDate else { return false }
            let firstTerm = state == .original || state == .firstCancelled
            let live = firstTerm || (state != .retryThird && state != .graceThird
                                                && UInt64(row.identifier) == newID)
            // A cancellation after observation invalidates that read. The
            // same paid term remains usable after checking the new status.
            let expectedRenewal = ![Phase.firstCancelled, .cancelled, .thirdCancelled].contains(state)
            if (firstTerm || UInt64(row.identifier) == newID) && row.autoRenewingEnabled != expectedRenewal {
                return false
            }
            return (end > now) == live
        }
    }

    func stillCurrent() -> Bool {
        guard let phase, !closedGrace() else { return false }
        return matches(phase, third ?? renewal, Date())
    }

    // The test clock projects a forced renewal onto a single term boundary.
    // Retry alone advances the read clock. It does not publish an irreversible
    // expiry event. Only a genuinely new verified transaction extends the term.
    func verify(_ fields: [String]) -> [String]? {
        defer { readyUntil = nil }
        let n = notice
        let identity = ["apple", n[1], order, n[3], n[4]]
        let now = Date()
        guard fields == ["verify"] + identity + [n[5]],
              let phase, !closedGrace(), let cutoff = readyUntil, now < cutoff,
              matches(phase, third ?? renewal, now) else { return nil }
        let prefix = [n[6],order,n[1]].joined(separator: "|")
        var rows = [prefix + "|1|0|purchased|1"]
        for change in firstPreferences { rows.append(prefix + "|\(rows.count+1)|0|\(change)|-") }
        let firstGap = firstPreferences.last == "cancelled"
        if graceEnd != nil {
            let kind = firstGap ? "verifiedGrace" : "grace"
            rows.append(prefix + "|\(rows.count+1)|1|\(kind)|2")
        }
        if renewal != nil {
            let kind = firstGap && graceEnd == nil ? "verifiedNextTerm" : "renewed"
            rows.append(prefix + "|\(rows.count+1)|\(recoveryHour)|\(kind)|3")
        }
        for change in preferences { rows.append(prefix + "|\(rows.count+1)|\(recoveryHour)|\(change)|-") }
        let secondGap = preferences.last == "cancelled"
        if secondGraceEnd != nil {
            let kind = secondGap ? "verifiedGrace" : "grace"
            rows.append(prefix + "|\(rows.count+1)|3|\(kind)|4")
        }
        if third != nil {
            let start = secondClosed ? 4 : 3
            let end = secondGraceEnd == nil ? 4 : 5
            let kind = secondGap && secondGraceEnd == nil ? "verifiedNextTerm" : "renewed"
            rows.append(prefix + "|\(rows.count+1)|\(start)|\(kind)|\(end)")
            for change in thirdPreferences { rows.append(prefix + "|\(rows.count+1)|\(start)|\(change)|-") }
        }
        return ["history"] + identity + rows.reversed()
    }
}
