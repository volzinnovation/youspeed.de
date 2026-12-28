import Foundation

// Six synthetic labels, one possible wrong pixel on the visible part.
// Use the original predicate on every retained reading.
private struct Window {
    let labels = ["ZONE 30", "30 ZONA", "ZONE 20", "ZONE 30 40", "ZONE", "30"]
    let grids: [[[UInt8]]]
    let cells: Int
    let guarded: Bool

    init(_ lines: [String], drift: Bool, guarded: Bool) {
        self.guarded = guarded
        precondition(lines.count == labels.count + (guarded ? 15 : 0))
        precondition(Set(lines).count == lines.count)
        let count = lines[0].utf8.count
        guard let h = [30, 42, 60, 84].first(where: { 10 * $0 * $0 == 3 * count }) else {
            preconditionFailure("Unknown grid")
        }
        precondition(lines.allSatisfy { $0.utf8.count == count && $0.utf8.allSatisfy { $0 == 48 || $0 == 49 } })
        cells = count
        let w = count / h
        grids = lines.map { line in
            let image = Array(line.utf8)
            guard drift else { return [image] }
            // Paint onto the panel at each possible displacement.
            var poses = [[UInt8]]()
            for dy in -1...1 {
                for dx in -1...1 {
                    var copy = [UInt8](repeating: 48, count: count)
                    for i in image.indices where image[i] == 49 {
                        let x = i / h + dx, y = i % h + dy
                        if (0..<w).contains(x) && (0..<h).contains(y) {
                            copy[x*h + y] = 49
                        }
                    }
                    poses.append(copy)
                }
            }
            return poses
        }
    }

    func read(_ row: String) -> String {
        let data = Array(row.utf8)
        guard data.count == cells, data.allSatisfy({ $0 == 48 || $0 == 49 || $0 == 63 }) else {
            return "invalid"
        }
        var yes = 0, no = 0, notes = 0
        let observed = data.indices.filter { data[$0] != 63 }
        func fits(_ image: [UInt8]) -> Bool {
            var mismatch = false
            for i in observed where data[i] != image[i] {
                if mismatch { return false }
                mismatch = true
            }
            return true
        }
        for (i, poses) in grids.enumerated() {
            if poses.contains(where: fits) {
                if i >= labels.count { notes += 1 }
                else if Zone.verifiesZoneText(labels[i], speed: 30) { yes += 1 } else { no += 1 }
            }
        }
        let verdict = yes + no == 0 ? "outside" : yes == 0 ? "opposes" : no == 0 ? "supports" : "ambiguous"
        let answer = notes > 0 ? "withheld" : verdict
        return "\(answer) \(yes) \(no)" + (guarded ? " \(notes)" : "")
    }
}

@main
struct ZoneWindow {
    static func main() {
        var frame: Window?
        while let line = readLine() {
            let guarded = line.hasPrefix("guard\t")
            if guarded || line.hasPrefix("bank\t") || line.hasPrefix("drift\t") {
                frame = Window(Array(line.components(separatedBy: "\t").dropFirst()),
                               drift: guarded || line.hasPrefix("drift\t"), guarded: guarded)
            } else {
                guard let frame else { preconditionFailure("Missing fixture") }
                print(frame.read(line))
            }
        }
    }
}
