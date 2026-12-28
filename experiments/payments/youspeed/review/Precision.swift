// The same synthetic elapsed times as the JVM, relative to a local origin.
typealias P = AppReviewPrompt
while let line = readLine() {
    let fields = line.split(separator: "\t")
    precondition(fields.count == 5)
    let prefs = Memory()
    let base = Date(timeIntervalSinceReferenceDate: 0)
    let origin = base.addingTimeInterval(65 + Double(fields[1])! / 1_000_000)
    if fields[0] == "write" {
        prefs.set(9, forKey: P.launchCountKey)
        let first = P(defaults: prefs, now: base)
        precondition(first.recordRequest(version: "example", now: origin))
        precondition(!first.isEligible(version: "example", now: origin))
        precondition(prefs.string(forKey: P.lastVersionKey) == "example")
        let stored = prefs.object(forKey: P.lastRequestKey) as! Date
        precondition(stored == origin)
        print(Int((stored.timeIntervalSinceReferenceDate * 1_000_000).rounded()))
    } else {
        precondition(fields[0] == "read")
        prefs.set(10, forKey: P.launchCountKey)
        if fields[2] != "-" {
            let time = Date(timeIntervalSinceReferenceDate: Double(fields[2])! / 1_000_000)
            prefs.set(time, forKey: P.lastRequestKey)
        }
        if fields[3] != "-" { prefs.set(String(fields[3]), forKey: P.lastVersionKey) }
        let now = origin.addingTimeInterval(P.cooldown + Double(fields[4])! / 1_000_000)
        let back = P(defaults: prefs, now: now.addingTimeInterval(-60))
        print(back.isEligible(version: "example", now: now) ? "yes" : "no")
    }
}
