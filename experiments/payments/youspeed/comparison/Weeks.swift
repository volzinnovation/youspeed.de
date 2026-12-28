// Private command-line comparison. No account is needed to keep or read either week.
import Foundation

private func integer(_ text: String, _ range: ClosedRange<Int>) -> Int? {
    guard let n = Int(text), String(n) == text, range.contains(n) else { return nil }
    return n
}

private struct Trip: Equatable {
    let path: String  // Explicit local group, never inferred from location or sent to the store.
    let start: Double
    let metres: Int
    let seconds: Int
    let observed: Int

    init?(_ args: [String]) {
        guard args.count == 7, ["A", "B"].contains(args[2]),
              let ms = integer(args[3], 946684800000...4102444799999),
              let distance = integer(args[4], 1...5000000),
              let span = integer(args[5], 1...172800),
              let sample = integer(args[6], 0...span) else { return nil }
        path = args[2]
        start = Double(ms) / 1000
        metres = distance
        seconds = span
        observed = sample
    }

    var row: [String: Any] {
        ["start": start, "distance": Double(metres), "duration": Double(seconds),
         "observed": Double(observed)]
    }
}

struct Weeks {
    private var trips = [String: Trip]()
    private var store: SpeedClient
    private let fresh: () -> SpeedClient

    init(client: @escaping () -> SpeedClient = { SpeedClient() }) {
        fresh = client
        store = client()
    }
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()

    private func week(ending day: Date) -> [Trip] {
        trips.values.filter {
            JournalHistoryRange.includes(start: $0.start, periodDays: 7, now: day, calendar: calendar)
        }
    }

    private func summary(_ selected: [Trip]) -> String {
        let days = JournalHistoryProjection.days(selected.map(\.row), calendar: calendar)
        return days.map { day in
            [Int(day.date.timeIntervalSince1970), day.tripCount, Int(day.distanceMetres),
             Int(day.durationSeconds), Int(day.observedSeconds)].map(String.init).joined(separator: ",")
        }.joined(separator: ";")
    }

    private func sample(_ selected: [Trip], _ path: String) -> [Int]? {
        let all = selected.filter { $0.path == path }
        let spans = all.filter { $0.seconds == $0.observed }.map(\.seconds).sorted()
        let n = spans.count
        guard n >= 3 else { return nil }
        let medianMs = (spans[(n-1)/2] + spans[n/2]) * 500
        return [n, all.count - n, medianMs]
    }

    mutating func process(_ args: [String]) -> String {
        switch args[0] {
        case "save":
            guard let trip = Trip(args), integer(args[1], 1...10000) != nil,
                  trips[args[1]] == nil || trips[args[1]] == trip else { return "reject" }
            trips[args[1]] = trip
            return "ok"
        case "remove":
            guard args.count == 2, trips.removeValue(forKey: args[1]) != nil else { return "reject" }
            return "ok"
        case "log", "compare":
            let free = args[0] == "log"
            guard args.count == (free ? 2 : 6),
                  let anchor = integer(args[1], 946684800...4102444799) else { return "reject" }
            let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(anchor)))
            let end = calendar.date(byAdding: .day, value: -1, to: today)!
            if free { return "days\t" + summary(week(ending: end)) }
            guard ["A", "B"].contains(args[2]), let hour = integer(args[5], 0...Int.max) else { return "reject" }
            // Only the first fictional profile opted into comparing these local trips.
            guard args[3] == "user-1",
                  store.permitsReport(owner: args[3], order: args[4], hour: hour) else { return "locked" }
            let earlier = calendar.date(byAdding: .day, value: -8, to: today)!
            guard let prior = sample(week(ending: earlier), args[2]),
                  let recent = sample(week(ending: end), args[2]) else { return "insufficient" }
            return "comparison\t" + (prior + recent + [recent[2] - prior[2]]).map(String.init).joined(separator: "\t")
        case "clear-access":
            guard args.count == 1 else { return "reject" }
            store = fresh()
            return "ok"
        default: return store.process(args)
        }
    }
}

#if !WEEK_STORE
@main
struct WeekHarness {
    static func main() {
        var fixture = Weeks()
        while let command = readLine() {
            print(fixture.process(command.components(separatedBy: "\t")))
        }
    }
}
#endif
