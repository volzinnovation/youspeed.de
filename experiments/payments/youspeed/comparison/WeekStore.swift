import Foundation

// Local test providers. The desktop comparison does not compile StoreKit code.
protocol WeekReceipt: AnyObject {
    var order: String { get }
    var hour: Int { get }
    var notice: [String] { get }
    func verify(_ fields: [String]) -> [String]?
    // This check may veto a verified answer. It can never create one.
    func stillCurrent() -> Bool
}

#if !WEEK_REPLAY
import StoreKit
import StoreKitTest

private let scope = "de.youspeed.SpeedConsumer"
private let releaseID = "speed-ios|youspeed|youspeed.de|iphone|apple|\(scope)|SpeedConsumer|\(Reports.sku)"

final class WeekOrder: WeekReceipt {
    private let session: SKTestSession
    let id: UInt
    let order: String
    let start: Int
    private let end: Int
    private var history: [String] = []
    private var last = "purchased"
    private(set) var hour: Int
    private(set) var queries = 0

    init(_ purchase: StoreKit.Transaction, _ session: SKTestSession) throws {
        guard purchase.environment == .xcode, purchase.appBundleID == "local.youspeed.reports.host",
              purchase.productID == Reports.sku, purchase.productType == .autoRenewable,
              purchase.originalID == purchase.id, purchase.revocationDate == nil,
              let id = UInt(exactly: purchase.id), let expiry = purchase.expirationDate,
              expiry > purchase.purchaseDate else {
            throw Activation.Unavailable(description: "Expected the original YouSpeed Xcode subscription")
        }
        self.id = id
        self.session = session
        order = "order-\(id)"
        start = Int(purchase.purchaseDate.timeIntervalSince1970 / 3600)
        hour = start
        end = Int(expiry.timeIntervalSince1970 / 3600)
        history = [[releaseID, order, "user-1", "1", String(start), "purchased", String(end)]
            .joined(separator: "|")]
    }

    var notice: [String] {
        ["notice", "user-1", order, scope, Reports.sku, order + "/1", releaseID]
    }

    func stillCurrent() -> Bool {
        let rows = session.allTransactions()
        guard rows.count == 1, let row = rows.first, row.identifier == id,
              row.productIdentifier == Reports.sku, row.cancelDate == nil,
              let expiry = row.expirationDate, expiry > Date(),
              Int(expiry.timeIntervalSince1970 / 3600) == end else { return false }
        return last == (row.autoRenewingEnabled ? "purchased" : "cancelled")
    }

    // Only the original order is modeled. The forced-expiry event occurs at
    // the term boundary in the synthetic history, even on an accelerated clock.
    func verify(_ fields: [String]) -> [String]? {
        let identity = ["apple", "user-1", order, scope, Reports.sku]
        guard fields == ["verify"] + identity + [order + "/1"] else { return nil }
        queries += 1
        let rows = session.allTransactions()
        guard rows.count == 1, let row = rows.first, row.identifier == id,
              row.productIdentifier == Reports.sku, let expiry = row.expirationDate else { return nil }
        let kind: String
        if row.cancelDate != nil {
            kind = "refunded"
        } else if expiry <= Date() {
            kind = "expired"
        } else {
            guard Int(expiry.timeIntervalSince1970 / 3600) == end else { return nil }
            kind = row.autoRenewingEnabled ? "purchased" : "cancelled"
        }
        if kind != last {
            guard last != "refunded", last != "expired" || kind == "refunded",
                  kind != "purchased" else { return nil }
            if kind == "expired" { hour = end }
            let event = [releaseID, order, "user-1", String(history.count + 1), String(hour), kind, "-"]
            history.append(event.joined(separator: "|"))
            last = kind
        }
        return ["history"] + identity + history.reversed()
    }
}

#endif

// One outstanding request. A ticket holds no report, account or trip data.
final class WeekScreen {
    final class Ticket {
        let term: Int
        init(_ term: Int) { self.term = term }
    }
    private var pending: Ticket?
    private var checking = false
    private var changed = false
    private var diary: Weeks
    private let receipt: any WeekReceipt
    var user = "user-1" { didSet { consent = false } }
    var consent = false { didSet { invalidate() } }
    var path = "A" { didSet { invalidate() } }
    var day: String { didSet { invalidate() } }

    private func invalidate() {
        pending = nil
        changed = true
    }

    init(_ receipt: any WeekReceipt, day: String) {
        self.receipt = receipt
        self.day = day
        diary = Weeks { SpeedClient(verify: receipt.verify) }
    }

    func edit(_ command: String) -> String {
        let args = command.components(separatedBy: "\t")
        guard ["save", "remove", "clear-access"].contains(args[0]) else { return "reject" }
        invalidate()
        return diary.process(args)
    }

    func log() -> String { diary.process(["log", day]) }

    func cachedStatus() -> String {
        diary.process(["read", user, receipt.order, String(receipt.hour)])
    }

    // Per order, only grace and renewal can extend the verified deadline.
    // Restoring access or switching off renewal leaves the same term intact.
    private func verifiedTerm() -> (end: Int, hour: Int, order: String)? {
        guard !checking, consent, user == "user-1" else { return nil }
        checking = true
        changed = false
        defer { checking = false }
        // Verification may synchronously trigger another UI action. Never
        // write a pre-edit diary back or issue a ticket for a changed view.
        let order = receipt.order
        var proposed = diary
        guard proposed.process(receipt.notice) == "ok", !changed, receipt.order == order else { return nil }
        diary = proposed
        let hour = receipt.hour
        let fields = diary.process(["read", user, order, String(hour)]).components(separatedBy: "\t")
        guard fields.count == 4, ["active", "cancelled", "grace"].contains(fields[0]),
              let end = Int(fields[2]), end > hour,
              receipt.order == order, receipt.stillCurrent(), !changed else { return nil }
        return (end, hour, order)
    }

    func select() -> Ticket? {
        invalidate()
        guard let term = verifiedTerm() else { return nil }
        let token = Ticket(term.end)
        pending = token
        return token
    }

    func present(_ ticket: Ticket) -> String? {
        guard pending === ticket else { return nil }
        pending = nil
        guard let term = verifiedTerm(), ticket.term == term.end else { return nil }
        let value = diary.process(["compare", day, path, user, term.order, String(term.hour)])
        return value.hasPrefix("comparison\t") || value == "insufficient" ? value : nil
    }
}
