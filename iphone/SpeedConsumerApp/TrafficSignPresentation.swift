import Foundation

enum SecondarySignDisplayPolicy {
    enum Presentation { case hidden, brief, persistent }
    static let lifetime: Duration = .seconds(3)

    static func presentation(_ classID: String, signCode: String? = nil, country: String = "DE") -> Presentation {
        let code = signCode ?? classID
        let national = code.hasPrefix(country + ":") ? String(code.dropFirst(3)) : code
        let base = String(national.prefix { $0 != "-" && $0 != "[" })
        if classID.hasPrefix("arrow_") || classID.hasPrefix("city:") || classID.hasPrefix("city_limit:") {
            return .hidden
        }
        switch country {
        case "DE":
            if ["209", "211", "214", "222", "274", "274.1", "274.2", "278", "282", "310", "311"].contains(base) {
                return .hidden
            }
            if germanWarnings.contains(base) { return .persistent }
        case "FR":
            if national.hasPrefix("B21") || ["EB10", "EB20", "B31", "B33", "B51", "B55"].contains(base) {
                return .hidden
            }
            if ["AB1", "AB2", "AB25"].contains(national) || national.range(of: "^A(?:K)?[0-9]", options: .regularExpression) != nil {
                return .persistent
            }
        case "BE":
            if national.hasPrefix("D1") || national.hasPrefix("D3") || ["F1", "F3", "C45", "C46"].contains(base) {
                return .hidden
            }
            if national.range(of: "^A[0-9]", options: .regularExpression) != nil { return .persistent }
        case "NL":
            if national.hasPrefix("C04") || ["D02", "D03", "D04", "D05", "D06", "D07", "A02", "A02-ZE", "F08", "H01", "H02"].contains(national) {
                return .hidden
            }
            if national.hasPrefix("J") || ["B03", "B04", "B05"].contains(national) { return .persistent }
        case "CH":
            if let number = Double(national), (2.32...2.41).contains(number) { return .hidden }
            if ["2.53", "2.58", "2.59.4b", "2.59.6a"].contains(national) { return .hidden }
            if national.hasPrefix("1.") || ["3.05", "3.06"].contains(national) { return .persistent }
        default: break
        }
        return .brief
    }

    private static let germanWarnings: Set<String> = [
        "101", "102", "103", "105", "112", "114", "117", "120", "121", "123", "124", "125",
        "131", "136", "138", "142", "151", "301"
    ]

    static func inventoryPresentation(_ sign: InventoryTrafficSign) -> Presentation {
        guard !["speed_limit", "speed_limit_end", "settlement_boundary"].contains(sign.kind),
              !sign.modelClasses.contains(where: { $0.hasPrefix("city:") || $0.hasPrefix("arrow_") }) else { return .hidden }
        return presentation(sign.code, country: String(sign.code.prefix(2)))
    }
}

/// Each continuously observed camera sign gets one display window. Keep the
/// deadline through alternating detections until that class has been absent.
struct SecondarySignDisplayWindow {
    private var windows: [String: (lastSeen: ContinuousClock.Instant, deadline: ContinuousClock.Instant)] = [:]

    mutating func observe(_ classID: String, at now: ContinuousClock.Instant) -> ContinuousClock.Instant {
        windows = windows.filter { now - $0.value.lastSeen < SecondarySignDisplayPolicy.lifetime }
        let deadline = windows[classID]?.deadline ?? now + SecondarySignDisplayPolicy.lifetime
        windows[classID] = (now, deadline)
        return deadline
    }
}

enum InventorySpeedEndCode {
    private static let expression = try! NSRegularExpression(
        pattern: "^DE:278(?:-([0-9]{1,3})|\\[([0-9]{1,3})(?:\\s*km/h)?\\])$")

    static func number(_ code: String) -> Int? {
        guard let match = expression.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) else { return nil }
        let captured = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
        guard let range = Range(captured, in: code) else { return nil }
        return Int(code[range])
    }
}

/// Reviewed presentation metadata. Reference aliases do not expand the model's
/// real class vocabulary or authorize a speed-limit change.
struct TrafficSignPresentationCatalog: Decodable, Sendable {
    struct Sign: Decodable, Equatable, Sendable {
        let classID: String
        let signCode: String?
        let imagePath: String?
        let label: [String: String]
        let displayEligible: Bool
        /// Reviewed phrases only. Missing metadata must remain silent.
        let speech: [String: String]?

        enum CodingKeys: String, CodingKey {
            case classID = "class_id", signCode = "sign_code", imagePath = "image_path"
            case label, speech, displayEligible = "display_eligible"
        }

        func localizedLabel(language: String = Bundle.main.preferredLocalizations.first ?? "en") -> String {
            label[String(language.prefix(2))] ?? label["en"] ?? classID
        }

        func spokenPhrase(language: String = Bundle.main.preferredLocalizations.first ?? "en") -> String? {
            let code = String(language.prefix(2)).lowercased()
            guard let phrase = speech?[code]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !phrase.isEmpty else { return nil }
            return phrase
        }

        func imageURL(bundle: Bundle = .main) -> URL? {
            guard let imagePath, imagePath.hasPrefix("tsr/sign-pictograms/"),
                  !imagePath.split(separator: "/").contains("..") else { return nil }
            // Keep the resource path relative to the bundle, independent of the working directory.
            let file = String(imagePath.dropFirst("tsr/".count)) as NSString
            return bundle.url(forResource: file.lastPathComponent, withExtension: nil,
                              subdirectory: file.deletingLastPathComponent)
        }

        func mobiDataContourURL(bundle: Bundle = .main) -> URL? {
            guard let imagePath, imagePath.hasSuffix(".png") else { return nil }
            let file = imagePath as NSString
            let directory: String
            switch file.deletingLastPathComponent {
            case "tsr/sign-pictograms/national/DE/png": directory = "sign-pictograms/national/DE/contours"
            case "tsr/sign-pictograms/png": directory = "sign-pictograms/contours"
            default: return nil
            }
            return bundle.url(forResource: file.lastPathComponent, withExtension: nil, subdirectory: directory)
        }
    }

    let schemaVersion: Int
    let country: String
    let classifierCheckpointSHA256: String
    let classLabels: [String]
    let signs: [Sign]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", country
        case classifierCheckpointSHA256 = "classifier_checkpoint_sha256"
        case classLabels = "class_labels", signs
    }

    static func bundledProjection(country: String, bundle: Bundle, documentation: Bool) throws -> Data {
        guard let baselineURL = bundle.url(forResource: "prolix-\(country.lowercased())-class-catalog-v1", withExtension: "json"),
              let mappingURL = bundle.url(forResource: country, withExtension: "json", subdirectory: "sign-mappings")
        else { throw CocoaError(.fileNoSuchFile) }
        return try coreProjection(modelData: Data(contentsOf: baselineURL), mappingData: Data(contentsOf: mappingURL),
                                  documentation: documentation)
    }

    static func coreProjection(modelData: Data, mappingData: Data, documentation: Bool) throws -> Data {
        guard var model = try JSONSerialization.jsonObject(with: modelData) as? [String: Any],
              let mapping = try JSONSerialization.jsonObject(with: mappingData) as? [String: Any],
              mapping["schema_version"] as? Int == 1,
              let country = model["country"] as? String, mapping["country"] as? String == country,
              let labels = model["class_labels"] as? [String], mapping["class_labels"] as? [String] == labels,
              let oldRows = model["signs"] as? [[String: Any]],
              let mappingRows = mapping["signs"] as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let modelRows = Dictionary(oldRows.compactMap { row in
            (row["class_id"] as? String).map { ($0, row) }
        }, uniquingKeysWith: { first, _ in first })
        model["signs"] = try mappingRows.map { source in
            guard let label = source["class_id"] as? String,
                  let referenceEligible = source["reference_eligible"] as? Bool else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var row = source
            let historical = modelRows[label]
            let sameIdentity = historical != nil && source["sign_code"] as? String == source["legacy_sign_code"] as? String
            // A directional catalogue example cannot resolve a legacy classifier output.
            let eligible = referenceEligible && (documentation || sameIdentity)
            row["sign_code"] = source[documentation ? "sign_code" : "legacy_sign_code"]
            row["display_eligible"] = eligible
            row["image_path"] = eligible ? source["image_path"] : NSNull()
            if !documentation || sameIdentity { row["speech"] = historical?["speech"] }
            return row
        }
        return try JSONSerialization.data(withJSONObject: model)
    }

    static func bundled(countryCode: String = "DE", bundle: Bundle = .main) -> Self? {
        let normalizedCountry = TrafficSignModelPackSelection.availableCountryCode(countryCode) ?? ""
        guard !normalizedCountry.isEmpty,
              let data = try? bundledProjection(country: normalizedCountry, bundle: bundle, documentation: false),
              let result = try? JSONDecoder().decode(Self.self, from: data),
              result.schemaVersion == 1, result.country == normalizedCountry,
              !result.classLabels.isEmpty, Set(result.classLabels).count == result.classLabels.count,
              result.classifierCheckpointSHA256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              Set(result.signs.map(\.classID)).count == result.signs.count else { return nil }
        guard normalizedCountry == "DE" else { return result }
        guard let packURL = bundle.url(forResource: "DE.panoramax-bootstrap", withExtension: "tsrmodelpack",
                                      subdirectory: "TSRModelPacks"),
              let packData = try? Data(contentsOf: packURL.appendingPathComponent("manifest.json")),
              let manifest = try? TrafficSignPackJSON.decoder().decode(TrafficSignModelPackManifest.self, from: packData),
              let classifier = manifest.classifier else { return nil }
        let labels = manifest.classMapping.map(\.classId)
        guard !labels.isEmpty, Set(labels).count == labels.count,
              Set(labels).isSubset(of: Set(result.classLabels)) else { return nil }
        return Self(schemaVersion: result.schemaVersion, country: result.country,
                    classifierCheckpointSHA256: classifier.sourceCheckpoint.sha256,
                    classLabels: labels, signs: result.signs)
    }

    func canRecognize(_ classID: String) -> Bool { classLabels.contains(classID) }
    func sign(for classID: String) -> Sign? { signs.first { $0.classID == classID } }

    /// Inventory codes and parsed source values are independent of the camera's
    /// class vocabulary. Only a reviewed exact artwork may show the ended speed.
    func sign(forInventory inventory: InventoryTrafficSign) -> Sign? {
        let code: String?
        if inventory.code == "DE:278" {
            if inventory.numericValue == nil || inventory.parameterStatus != "parsed_source_value" {
                return sign(for: "DE:278")
            }
            guard inventory.parameterStatus == "parsed_source_value",
                  inventory.unit == nil || inventory.unit == "km/h",
                  let value = inventory.numericValue, let speed = Int(exactly: value) else { return nil }
            code = "DE:278-\(speed)"
        } else if inventory.code.hasPrefix("DE:278") {
            // The explicit source code takes precedence over conflicting metadata.
            guard let speed = InventorySpeedEndCode.number(inventory.code) else { return nil }
            code = "DE:278-\(speed)"
        } else {
            code = inventory.pictogramCode
        }
        guard let code else { return nil }
        return signs.first { $0.signCode == code && $0.displayEligible && $0.imagePath != nil }
    }

    func endSign(for action: TrafficSignStructuralAction, recognizedClassID: String?) -> Sign? {
        if let recognizedClassID, let sign = sign(for: recognizedClassID),
           sign.displayEligible, sign.imagePath != nil { return sign }
        switch action {
        case .maximumSpeedEnd(let speed):
            if country == "DE", let speed, let sign = endSign(for: "DE:278-\(speed)") { return sign }
            return endSign(for: country == "DE" ? "DE:278" : "maxspeed:end")
        case .allRestrictionsEnd: return endSign(for: country == "FR" ? "B31" : "no:end")
        case .zoneEnd(let speed):
            return endSign(for: country == "FR" ? "B51" : speed.map { "zone:\($0):end" } ?? "zone:end")
        case .pedestrianZoneEnd: return endSign(for: country == "FR" ? "B55" : "zone:pedestrian:end")
        case .motorwayExit: return endSign(for: country == "FR" ? "C208" : "motorway:end")
        case .motorroadExit: return endSign(for: country == "FR" ? "C108" : "trunk:end")
        default: return nil
        }
    }

    func endSign(for classID: String) -> Sign? {
        // Use the recognized national artwork when available; numeric classes
        // without an artwork use that country's official end-restrictions sign.
        if let sign = sign(for: classID), sign.displayEligible, sign.imagePath != nil { return sign }
        if classID == "DE:274.2" || (country == "DE" && classID == "zone:end") {
            return sign(for: "zone:30:end")
        }
        // A round end-restrictions sign must never stand in for a zone end.
        guard classID == "maxspeed:end" || classID.hasPrefix("B33-") else { return nil }
        return sign(for: country == "FR" ? "B31" : "no:end")
    }
}

/// Selects only model packs that are actually bundled in the app. The map
/// bundle remains the authority for the active country; this helper only
/// normalizes its ISO-2/ISO-3 country code to an embedded TSR pack.
enum TrafficSignModelPackSelection {
    // CH is bundled for evaluation/shadow use; registry rollout and production
    // selection remain blocked by the manifest's explicit review gates.
    static let bundledCountryCodes: Set<String> = ["DE", "FR", "NL", "BE", "CH"]

    static func availableCountryCode(_ raw: String?) -> String? {
        guard let country = PenaltyCountryCode.alpha2(raw), bundledCountryCodes.contains(country) else {
            return nil
        }
        return country
    }
}

/// A separate display stream uses classifier acceptance, before speed-oriented
/// fusion selects its candidate. It never activates or persists a road rule.
struct TrafficSignDisplayObservation: Equatable, Sendable {
    let classID: String
    let classifierScore: Double
    let timestamp: Date
    let affectsSpeed: Bool
    let isSpeedLimitEnd: Bool
    let classifierCheckpointSHA256: String
    var applicabilityDecision: TSRApplicabilityDecision? = nil

    init(
        classID: String,
        classifierScore: Double,
        timestamp: Date,
        affectsSpeed: Bool,
        isSpeedLimitEnd: Bool = false,
        classifierCheckpointSHA256: String
    ) {
        self.classID = classID
        self.classifierScore = classifierScore
        self.timestamp = timestamp
        self.affectsSpeed = affectsSpeed
        self.isSpeedLimitEnd = isSpeedLimitEnd
        self.classifierCheckpointSHA256 = classifierCheckpointSHA256
    }

    static func accepted(from primaryDetections: [TrafficSignDetection], timestamp: Date, classifierCheckpointSHA256: String?, preferSecondary: Bool = false, country: String = "DE") -> Self? {
        guard let classifierCheckpointSHA256 else { return nil }
        guard let detection = acceptedDetection(from: primaryDetections, preferSecondary: preferSecondary,
                                                country: country) else { return nil }
        let candidate = TrafficSignRecognitionCandidate(
            rawClassId: detection.rawClassId, rawLabel: detection.rawLabel,
            semanticKind: detection.semantic.kind.rawValue, value: detection.semantic.value,
            unit: detection.semantic.unit, rawScore: detection.rawScore,
            calibratedConfidence: detection.calibratedConfidence,
            boundingBox: detection.boundingBox, trackId: nil, evidenceFrames: 1
        )
        let action = TrafficSignStructuralAction.normalized(from: candidate)
        return Self(classID: detection.rawClassId,
                    classifierScore: detection.classifierRawScore ?? detection.rawScore,
                    timestamp: timestamp,
                    affectsSpeed: action.passageEventEligible,
                    isSpeedLimitEnd: action.isSpeedLimitEnd,
                    classifierCheckpointSHA256: classifierCheckpointSHA256)
    }

    /// Shared selection keeps the OCR source attached to the exact admitted sign.
    static func acceptedDetection(from primaryDetections: [TrafficSignDetection], preferSecondary: Bool = false,
                                  country: String = "DE") -> TrafficSignDetection? {
        let accepted = primaryDetections.filter {
            let score = $0.classifierRawScore ?? $0.rawScore
            let detectorScore = $0.detectorRawScore ?? $0.rawScore
            return $0.rawClassId != "bad" && !$0.rawClassId.hasPrefix("bad:")
                && $0.boundingBox.isValid && score.isFinite && detectorScore.isFinite
                && (0.25...1).contains(detectorScore) && (0.9...1).contains(score)
                && $0.classThreshold.isFinite && score >= $0.classThreshold
        }.sorted {
            let left = $0.classifierRawScore ?? $0.rawScore
            let right = $1.classifierRawScore ?? $1.rawScore
            if left != right { return left > right }
            if $0.boundingBox.area != $1.boundingBox.area { return $0.boundingBox.area > $1.boundingBox.area }
            return $0.rawClassId < $1.rawClassId
        }
        let secondary = preferSecondary ? accepted.first {
            $0.semantic.kind == .unknown &&
                SecondarySignDisplayPolicy.presentation($0.rawClassId, country: country) != .hidden
        } : nil
        return secondary ?? accepted.first
    }
}

struct TrafficSignDisplayState {
    private(set) var sign: TrafficSignPresentationCatalog.Sign?
    private var lastAcceptedAt = Date.distantPast

    @discardableResult
    mutating func consume(_ observation: TrafficSignDisplayObservation?, catalog: TrafficSignPresentationCatalog?,
                          canPresent: (TrafficSignPresentationCatalog.Sign) -> Bool = { _ in true }) -> Bool {
        guard let observation, observation.timestamp.timeIntervalSince1970.isFinite,
              observation.timestamp > lastAcceptedAt else { return false }
        lastAcceptedAt = observation.timestamp
        guard let catalog, observation.classifierCheckpointSHA256 == catalog.classifierCheckpointSHA256,
              catalog.canRecognize(observation.classID) else { return false }
        // A numeric primary limit does not end an unrelated secondary sign.
        // Applicable typed ends/town transitions invalidate after admission.
        guard !observation.affectsSpeed else { return false }
        guard let next = catalog.sign(for: observation.classID), next.displayEligible, next.imagePath != nil,
              SecondarySignDisplayPolicy.presentation(next.classID, signCode: next.signCode, country: catalog.country) != .hidden,
              canPresent(next) else { return false }
        sign = next
        return true
    }

    mutating func invalidate(at timestamp: Date) {
        guard timestamp.timeIntervalSince1970.isFinite, timestamp >= lastAcceptedAt else { return }
        lastAcceptedAt=timestamp
        sign=nil
    }

    mutating func reset() { self = Self() }
}

/// Only fresh observations can speak. Continuous visibility never repeats, even
/// across track fragmentation or alternating detections. No speech is queued.
struct TrafficSignSecondarySpeechGate {
    private var lastSeen: [String: Date] = [:]
    private var spokenSinceGap = Set<String>()
    private var newestObservation = Date.distantPast
    private var lastSpoken = Date.distantPast

    /// A primary announcement may already include this secondary phrase even
    /// when the secondary-only cooldown would have deferred it.
    mutating func recordSpoken(classID: String, observedAt: Date, now: Date) {
        guard !classID.isEmpty else { return }
        lastSeen[classID] = observedAt
        spokenSinceGap.insert(classID)
        newestObservation = max(newestObservation, observedAt)
        lastSpoken = now
    }

    mutating func shouldEmit(classID: String, observedAt: Date, now: Date, canSpeak: Bool) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        guard !classID.isEmpty, age.isFinite, (0...2).contains(age),
              observedAt > newestObservation else { return false }
        newestObservation = observedAt
        if let previous = lastSeen[classID], observedAt.timeIntervalSince(previous) >= 8 {
            spokenSinceGap.remove(classID)
        }
        lastSeen[classID] = observedAt
        guard canSpeak, !spokenSinceGap.contains(classID),
              now.timeIntervalSince(lastSpoken) >= 3 else { return false }
        spokenSinceGap.insert(classID)
        lastSpoken = now
        return true
    }

    mutating func reset() { self = Self() }
}
