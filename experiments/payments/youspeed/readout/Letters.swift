import Foundation

@main
struct Letters {
    static func main() {
        while let line = readLine() {
            let fields = line.components(separatedBy: "\t")
            precondition(fields.count == 7)
            if fields[0] == "zone" {
                print(Zone.verifiesZoneText(fields[5], speed: 30))
                continue
            }
            let candidates = TrafficSignOCRLanguageContext.languages(for: fields[0])
            let passes = (0...1).compactMap { i -> TrafficSignOCRPass? in
                let raw = fields[5+i]
                return raw == "-" ? nil : TrafficSignOCRPass(text: raw, confidence: Double(fields[2+i])!,
                                                             scale: i+1, uncoveredInk: fields[4] == "1")
            }
            let chosen = TrafficSignOCRQuality.selected(passes)
            let decision = TrafficSignOCRQuality.decision(passes: passes, nativeWidth: Int(fields[1])!)
            let raw = chosen?.text ?? ""
            let accepted = decision == "accepted"
            let language = accepted ? TrafficSignOCRLanguageContext.resolve(text: raw, candidates: candidates) : nil
            let window = accepted ? TrafficSignSupplementaryTimeWindow.parse(raw)?.displayText : nil
            let display = accepted ? (window ?? TrafficSignOCRTextFormatting.display(raw)) : "-"
            print([decision,String(chosen?.scale ?? 0),language ?? "-",window ?? "-",display].joined(separator: "\t"))
        }
    }
}
