// Standalone Foundation proposal. Input consists only of synthetic memory buffers.
import CryptoKit
import Foundation

private enum Document: String {
    case shared, model_de, model_ch, model_be, model_fr, model_nl

    func label(german: Bool) -> String {
        let country: String
        switch self {
        case .model_de: country = german ? "Deutschland" : "Germany"
        case .model_ch: country = german ? "Schweiz" : "Switzerland"
        case .model_fr: country = german ? "Frankreich" : "France"
        case .model_nl: country = german ? "Niederlande" : "Netherlands"
        case .model_be: country = german ? "Belgien" : "Belgium"
        case .shared: return german ? "Gemeinsame Hinweise" : "Shared notices"
        }
        return (german ? "Verkehrszeichen · " : "Traffic signs · ") + country
    }
}

private struct Entry {
    let document: Document
    let digest: Data

    func inspect(_ data: Data?) -> (reason: String, text: String?) {
        guard let data else { return ("missing", nil) }
        guard let text = String(validating: data, as: UTF8.self) else { return ("encoding", nil) }
        var nonblank = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 9, 10, 13, 0x200b, 0x2060: continue
            case 0...31, 127...159, 0x202a...0x202e, 0x2066...0x2069, 0xfeff, 0xfffd:
                return ("review", nil)
            default:
                if !scalar.properties.isWhitespace { nonblank = true }
            }
        }
        guard nonblank else { return ("blank", nil) }
        guard digest == Data(SHA256.hash(data: data)) else { return ("mismatch", nil) }
        return ("ok", text)
    }

    func read(_ language: String, _ main: Data?, _ fallback: Data?) -> String {
        let title = document.label(german: language == "de")
        let current = inspect(main)
        let other: (String, String?) = current.text == nil ? inspect(fallback) : ("unused", nil)
        let text = (current.text ?? other.1).map { Data($0.utf8).base64EncodedString() } ?? "-"
        return [document.rawValue, title, current.reason, other.0, text].joined(separator: "\t")
    }
}

private func bytes(_ field: String) -> Data? {
    guard field != "-" else { return nil }
    guard let data = Data(base64Encoded: field) else { exit(65) }
    return data
}

while let line = readLine() {
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 5, let id = Document(rawValue: fields[0]),
          ["de", "en"].contains(fields[1]), let digest = bytes(fields[2]), digest.count == 32
    else { exit(65) }
    print(Entry(document: id, digest: digest).read(fields[1], bytes(fields[3]), bytes(fields[4])))
}
