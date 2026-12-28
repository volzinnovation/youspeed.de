// Synthetic callbacks only. No charges or access to a physical device.
import Foundation

struct Driving {
    // Existing features have no dependency on the optional reports state.
    let available = ["warnings", "maps", "trip-log"]
}

struct Callback: Equatable {
    let order: String
    let account: String
    let revision: Int
    let at: Int
    let kind: String
    let until: Int?

    init?(_ line: String) {
        let v = line.components(separatedBy: "|")
        let scope = ["speed-ios", "youspeed", "youspeed.de", "iphone", "apple",
                     "de.youspeed.SpeedConsumer", "SpeedConsumer", Reports.sku]
        guard v.count == 14, Array(v.prefix(8)) == scope,
              v[8].wholeMatch(of: /order-[0-9]+/) != nil,
              v[9].wholeMatch(of: /user-[0-9]+/) != nil,
              let n = Int(v[10]), n > 0, let time = Int(v[11]), time >= 0 else { return nil }
        order = v[8]
        account = v[9]
        revision = n
        at = time
        kind = v[12]
        until = Int(v[13])
        #if WEEK_STORE && !WEEK_REPLAY
        if kind == "verifiedNextTerm" || kind == "verifiedGrace" {
            guard let until, until > time else { return nil }
            return
        }
        #endif
        if ["purchased", "grace", "renewed"].contains(kind) {
            guard let until, until > time else { return nil }
        } else if v[13] != "-" { return nil }
    }
}

struct Access {
    var status = "free"
    var tier = "-"
    var until: Int?

    mutating func reduce(_ event: Callback) -> Bool {
        let active = ["active", "cancelled", "grace"].contains(status)
        let live = active && event.at < (until ?? 0)
        switch event.kind {
        case "pending" where status == "free": status = "pending"
        case "interrupted" where status == "pending": status = "interrupted"
        case "cancelled" where ["pending", "interrupted"].contains(status): status = "abandoned"
        case "purchased" where ["free", "pending", "interrupted"].contains(status):
            self = Access(status: "active", tier: "base", until: event.until)
        case "restored" where live: break
        case "upgraded" where live && tier == "base" && status == "active": tier = "plus"
        case "cancelled" where live && status != "cancelled": status = "cancelled"
        #if WEEK_STORE
        // Only the local StoreKit comparison emits preference changes.
        // Opting in again cannot create a term or move its end.
        case "autoRenewOn" where live && status == "cancelled": status = "active"
        #endif
        #if WEEK_STORE && !WEEK_REPLAY
        // The same expired transaction can have a verified grace
        // deadline without evidence of another successful payment.
        case "verifiedGrace" where status == "cancelled" && until == event.at
            && (event.until ?? 0) > event.at:
            status = "grace"
            until = event.until
        // A distinct verified transaction at the paid boundary can bridge
        // a missed preference change. Keep the prior opt-out in the log.
        case "verifiedNextTerm" where status == "cancelled" && until == event.at
            && (event.until ?? 0) > event.at:
            status = "active"
            until = event.until
        #endif
        case "grace" where status == "active" && until == event.at:
            status = "grace"
            until = event.until
        case "renewed" where active && status != "cancelled" && event.at <= (until ?? 0)
            && (event.until ?? 0) > (until ?? 0):
            status = "active"
            until = event.until
        case "expired" where active && !live: self = Access(status: "expired")
        case "revoked", "refunded":
            guard active || status == "expired" else { return false }
            self = Access(status: event.kind)
        default: return false
        }
        return true
    }
}

struct Reports {
    static let sku = "test.youspeed.speed-ios.year"
    private var records: [String: [Callback]] = [:]
    private var grants: [String: Access] = [:]

    // A disconnected device can receive duplicate receipts in reverse order.
    mutating func reconcile(_ rows: [String]) -> Bool {
        let callbacks = rows.compactMap(Callback.init)
        guard callbacks.count == rows.count else { return false }
        var copy = self
        for e in callbacks.sorted(by: { $0.revision < $1.revision }) {
            let history = copy.records[e.order, default: []]
            if e.revision <= history.count {
                guard history[e.revision - 1] == e else { return false }
                continue
            }
            guard e.revision == history.count + 1 else { return false }
            if let last = history.last, last.account != e.account || e.at < last.at { return false }
            #if WEEK_STORE && !WEEK_REPLAY
            // A cancellation during grace cannot start another grace
            // interval. Require a paid term since the previous grace.
            if e.kind == "verifiedGrace" {
                guard let term = history.last(where: { $0.until != nil }),
                      ["purchased", "renewed", "verifiedNextTerm"].contains(term.kind) else { return false }
            }
            #endif
            var value = copy.grants[e.order, default: Access()]
            guard value.reduce(e) else { return false }
            copy.grants[e.order] = value
            copy.records[e.order, default: []].append(e)
        }
        self = copy
        return true
    }

    func read(order: String, account: String, hour: Int) -> Access {
        guard let last = records[order]?.last, last.account == account, hour >= last.at,
              let access = grants[order] else { return Access() }
        if let until = access.until, hour >= until { return Access(status: "expired") }
        return access
    }
}
