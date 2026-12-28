// Input comes only from the local Python conformance harness.
let driving = Driving()
var reports = Reports()
while let line = readLine() {
    let v = line.components(separatedBy: "\t")
    switch v[0] {
    case "reset": reports = Reports()
    case "deliver": print(reports.reconcile(Array(v.dropFirst())) ? "ok" : "reject")
    case "read":
        guard v.count == 4, let hour = Int(v[3]) else { fatalError("invalid test row") }
        let value = reports.read(order: v[1], account: v[2], hour: hour)
        print([value.status, value.tier, value.until.map(String.init) ?? "-",
               driving.available.joined(separator: ",")].joined(separator: "\t"))
    default: fatalError("unexpected test command")
    }
}
