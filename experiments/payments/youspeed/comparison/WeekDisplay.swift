// Desktop counterpart to the serial Play double. No production store API.
import Foundation

private final class Reply: WeekReceipt {
    let session = UUID().uuidString.lowercased()
    var order = "order-1"
    var hour = 0
    private var checks = 0

    var notice: [String] {
        let app = "de.youspeed.SpeedConsumer"
        let release = "speed-ios|youspeed|youspeed.de|iphone|apple|\(app)|SpeedConsumer|\(Reports.sku)"
        return ["notice", "user-1", order, app, Reports.sku, order + "/1", release]
    }

    func verify(_ fields: [String]) -> [String]? {
        guard checks < Int.max else { return nil }
        checks += 1
        let key = "read-\(session)-\(checks)"
        print(([key] + fields).joined(separator: "\t"))
        fflush(nil)
        guard let reply = readLine()?.components(separatedBy: "\t"), reply.first == key else { return nil }
        return Array(reply.dropFirst())
    }

    // This serial desktop script has no independent local store rows.
    func stillCurrent() -> Bool { true }

    func setHour(_ text: String) -> Bool {
        guard let n = Int(text), n >= 0, String(n) == text else { return false }
        hour = n
        return true
    }
}

@main
struct DisplayConsole {
    static func main() {
        let reply = Reply()
        let screen = WeekScreen(reply, day: "")
        var selected: (key: String, ticket: WeekScreen.Ticket)?
        var count = 0

        func run(_ command: String) -> String {
            let args = command.components(separatedBy: "\t")
            if args == ["log"] { return screen.log() }
            if args.count == 2 && args[0] == "status" {
                return reply.setHour(args[1]) ? screen.cachedStatus() : "reject"
            }
            if args[0] == "show" {
                guard args.count == 3, let pending = selected, args[1] == pending.key else { return "hidden" }
                selected = nil
                guard reply.setHour(args[2]) else { return "hidden" }
                return screen.present(pending.ticket) ?? "hidden"
            }
            selected = nil
            if ["save", "remove", "clear-access"].contains(args[0]) { return screen.edit(command) }
            guard args.count == 2 else { return "reject" }
            let value = args[1]
            switch args[0] {
            case "select":
                guard !screen.day.isEmpty, count < Int.max, reply.setHour(value),
                      let ticket = screen.select() else { return "hidden" }
                count += 1
                let key = "\(reply.session)-\(count)"
                selected = (key, ticket)
                return "selected\t" + key
            case "order" where ["order-1", "order-2"].contains(value):
                screen.consent = false
                reply.order = value
            case "user" where ["user-1", "user-2"].contains(value): screen.user = value
            case "consent" where ["yes", "no"].contains(value): screen.consent = value == "yes"
            case "path" where ["A", "B"].contains(value): screen.path = value
            case "day":
                guard let n = Int(value), String(n) == value, (946684800...4102444799).contains(n) else {
                    return "reject"
                }
                screen.day = value
            default: return "reject"
            }
            return "ok"
        }

        print("session\t" + reply.session)
        fflush(nil)
        while let command = readLine() {
            print(run(command))
            fflush(nil)
        }
    }
}
