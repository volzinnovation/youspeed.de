import Foundation

// The reference calls only deterministic functions. It starts no recognizer or voice.
@main
struct Transcript {
    static func main() {
        while let line = readLine() {
            let fields = line.components(separatedBy: "\t")
            precondition(fields.count == 7)
            let candidates = TrafficSignOCRLanguageContext.languages(for: fields[0])
            var hypotheses: [String: Double] = [:]
            for item in fields[1].split(separator: ",") where item != "-" {
                let score = item.split(separator: "=")
                hypotheses[String(score[0])] = Double(score[1])!
            }
            let passes = fields.suffix(2).enumerated().compactMap { i, raw -> TrafficSignOCRPass? in
                guard raw != "-" else { return nil }
                return TrafficSignOCRPass(text: raw, confidence: Double(fields[3])!,
                                          scale: i+1, uncoveredInk: fields[4] == "1")
            }
            let chosen = TrafficSignOCRQuality.selected(passes)
            let decision = TrafficSignOCRQuality.decision(passes: passes, nativeWidth: Int(fields[2])!)
            let text = chosen?.text ?? ""
            let accepted = decision == "accepted"
            let best = accepted ? TrafficSignOCRLanguageContext.resolve(
                text: text, candidates: candidates, hypotheses: hypotheses) : nil
            let fallback = accepted ? TrafficSignOCRLanguageContext.resolve(text: text, candidates: candidates) : nil
            let shown = accepted ? TrafficSignOCRTextFormatting.display(text) : "-"
            let spoken = best.map { TrafficSignOCRTextFormatting.speech(text, language: $0) }
            let result = [candidates.joined(separator: ","), decision, String(chosen?.scale ?? 0),
                          best ?? "-", fallback ?? "-", shown, spoken ?? "-"]
            print(result.joined(separator: "\t"))
        }
    }
}
