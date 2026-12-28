// Command-line fixture compiled with the existing Swift reports model, without StoreKit.
import Foundation

private let bundle = "de.youspeed.SpeedConsumer"
private let release = "speed-ios|youspeed|youspeed.de|iphone|apple|\(bundle)|SpeedConsumer|\(Reports.sku)"

private func tick(_ text: String) -> Int? {
    guard let n = Int(text), n >= 0, String(n) == text else { return nil }
    return n
}

struct SpeedClient {
    typealias Verification = ([String]) -> [String]?
    private let verify: Verification
    private var reports = Reports()
    private var latest: [String: Int] = [:]

    // The local model binds each verified order to one owner. A repeated
    // receipt must not undo an expiry already observed in this session.
    private var expiredAt: [String: Int] = [:]

    init(verify: @escaping Verification = { request in
        print(request.joined(separator: "\t"))
        fflush(nil)
        return readLine()?.components(separatedBy: "\t")
    }) {
        self.verify = verify
    }

    private mutating func access(owner: String, order: String, hour: Int) -> Access {
        let value = reports.read(order: order, account: owner, hour: hour)
        if value.status == "expired" {
            expiredAt[order] = max(hour, expiredAt[order] ?? 0)
        }
        if let end = value.until, let seen = expiredAt[order], end <= seen {
            return Access(status: "expired")
        }
        return value
    }

    mutating func permitsReport(owner: String, order: String, hour: Int) -> Bool {
        let value = access(owner: owner, order: order, hour: hour)
        return value.tier != "-" && (value.until ?? 0) > hour
    }

    mutating func process(_ args: [String]) -> String {
        guard args.count >= 3, args[1].wholeMatch(of: /user-[0-9]+/) != nil,
              args[2].wholeMatch(of: /order-[0-9]+/) != nil else { return "reject" }
        let owner = args[1], order = args[2]
        if args[0] == "read" {
            guard args.count == 4, let hour = tick(args[3]) else { return "reject" }
            let value = access(owner: owner, order: order, hour: hour)
            return [value.status, value.tier, value.until.map(String.init) ?? "-",
                    Driving().available.joined(separator: ",")].joined(separator: "\t")
        }

        // A transaction revision can be old, but the reply must include it.
        guard args.count == 7, args[0] == "notice", args[3] == bundle, args[4] == Reports.sku,
              args[6] == release, let match = args[5].wholeMatch(of: /(order-[0-9]+)\/([1-9][0-9]*)/),
              match.1 == order, let revision = Int(match.2) else { return "reject" }
        let key = ["apple", owner, order, bundle, Reports.sku]
        guard let reply = verify(["verify"] + key + [args[5]]),
              Array(reply.prefix(6)) == ["history"] + key else { return "reject" }
        let batch = Array(reply.dropFirst(6))
        guard batch.count >= max(revision, latest[order] ?? 0) else { return "reject" }
        for (index, row) in batch.reversed().enumerated() {
            let v = row.components(separatedBy: "|")
            guard v.count == 14, v[8] == order, v[9] == owner, v[10] == String(index + 1),
                  tick(v[11]) != nil, v[13] == "-" || tick(v[13]) != nil else { return "reject" }
        }
        // The P3 model checks every release field and transition and commits atomically.
        guard reports.reconcile(batch) else { return "reject" }
        latest[order] = batch.count
        return "ok"
    }
}

#if !TRIP_COMPARISON
@main
struct SpeedHarness {
    static func main() {
        var client = SpeedClient()
        while let command = readLine() {
            if command == "reinstall" { client = SpeedClient(); print("ok") }
            else { print(client.process(command.components(separatedBy: "\t"))) }
            fflush(nil)
        }
    }
}
#endif
