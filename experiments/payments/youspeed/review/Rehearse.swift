import Foundation

// Only dictionaries, relative timestamps and synthetic switches.
final class Memory {
    private var data = [String:Any]()
    func set(_ value: Any, forKey key: String) { data[key] = value }
    func bool(forKey key: String) -> Bool { data[key] as? Bool ?? false }
    func integer(forKey key: String) -> Int { data[key] as? Int ?? 0 }
    func string(forKey key: String) -> String? { data[key] as? String }
    func object(forKey key: String) -> Any? { data[key] }
}

func safe(_ state: String, _ now: Date) -> Bool {
    let ages: [String:TimeInterval] = ["future": -0.001, "edge": 3.0, "old": 3.001]
    let age = ages[state] ?? 0
    let speed: Double? = state == "none" ? nil : state == "nan" ? .nan : state == "move" ? 0.1 : 0
    let dashboard = ["screenshot","log","data","intro","gps"]
    let interrupted = ["trips","settings","manager","legal","debug","clips","gallery",
                       "calibration","capture","saving","error"]
    return AppReviewPrompt.isSafeToRequest(speedKmh:speed,
        stationaryObservedAt:state == "missing" ? nil : now.addingTimeInterval(-age), now:now,
        inTunnel:state == "tunnel", buttonsVisible:state != "hidden",
        dashboardReady:!dashboard.contains(state), active:state != "pause",
        interrupted:interrupted.contains(state))
}

func play(_ before: String, _ prompt: AppReviewPrompt, _ version: String) -> Int {
    var safeSince: Date?
    for second in 0...80 {
        let now = Date(timeIntervalSinceReferenceDate:Double(second))
        let state = before == "reset" && second == 64 ? "settings" :
            before == "last" && second == 65 ? "move" : before == "blocked" ? "gps" : "ready"
        func reviewRequestIsSafe(at instant: Date) -> Bool { safe(state, instant) }
        // INSERT_DECISION
    }
    return -1
}

func exercise(_ before: String, _ after: String) -> String {
    typealias P = AppReviewPrompt
    let base = Date(timeIntervalSinceReferenceDate:0)
    let prefs = Memory()
    prefs.set(before == "few" ? 8 : 9, forKey:P.launchCountKey)
    if before == "rated" { prefs.set(true, forKey:P.ratedKey) }
    if before == "version" { prefs.set("example", forKey:P.lastVersionKey) }
    if ["cooldown","limit"].contains(before) {
        prefs.set(base.addingTimeInterval((before == "limit" ? 66.0 : 100.0)-15552000.0), forKey:P.lastRequestKey)
    }
    let prompt = P(defaults:prefs, enabled:before != "disabled", now:base)
    let tick = play(before, prompt, "example")
    precondition(prompt.attemptedThisLaunch == (tick >= 0))
    let comparisonTime = base.addingTimeInterval(Double(tick+2))
    if tick >= 0 {
        precondition(prefs.object(forKey:P.lastRequestKey) as? Date == base.addingTimeInterval(Double(tick)))
        precondition(!prompt.recordRequest(version:"another",now:base.addingTimeInterval(20000000)))
        precondition(!prefs.bool(forKey:P.ratedKey))
    }
    // A second independent predicate check, not a second iPhone presentation.
    return String(tick)+"\t"+String(safe(after, comparisonTime))
}

while let line = readLine() {
    let fields = line.components(separatedBy:"\t")
    print(exercise(fields[0], fields[1]))
}
