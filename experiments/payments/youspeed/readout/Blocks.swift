import Foundation

// The reference sees no scores on a miss. It still runs its ordinary line checks.
private var mode = ""
private var probes = [String]()

func supplied(_ part: String) -> [String: Double] {
    probes.append(part)
    if mode == "miss" || mode == "empty" { return [:] }
    return [part == "Bravo Example" ? "fr" : "de": 0.9]
}

@main
struct Blocks {
    static func main() {
        typealias Context = TrafficSignOCRLanguageContext
        while let row = readLine() {
            let fields = row.components(separatedBy: "\t")
            precondition(fields.count == 3)
            let text = String(data: Data(base64Encoded: fields[2])!, encoding: .utf8)!
            Context.configure(countryCode: fields[0])
            probes.removeAll()
            mode = fields[1]
            if mode != "read" { Context.prepare(text: text, candidates: Context.recognitionLanguages) }
            let locale = Context.speechLanguage(for: text) ?? "-"
            print("\(locale)\t\(probes.count)")
        }
    }
}
