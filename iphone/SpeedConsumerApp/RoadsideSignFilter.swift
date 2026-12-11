import Foundation

/// Upright, full-source-image coordinates. These are image edges, not metric ground positions.
struct RoadsideSignRoadRow: Equatable, Sendable {
    let y: Double
    let leftX: Double
    let rightX: Double
}
struct RoadsideSignGeometry: Sendable {
    let captureSessionID: String
    let captureHostSeconds: Double
    let imageWidth: Int
    let imageHeight: Int
    let rotationDegrees: Int
    let calibrationRevision: String
    let rows: [RoadsideSignRoadRow]
    let reliable: Bool
}
struct RoadsideSignFrame: Sendable {
    let scopeID: String
    let captureSessionID: String?
    let captureHostSeconds: Double?
    let imageWidth: Int
    let imageHeight: Int
    let rotationDegrees: Int
    let calibrationRevision: String?
    let drivesOnLeft: Bool
    let roadContextReliable: Bool
}
struct RoadsideSignObservation: Sendable {
    let candidateID: String
    let trackID: String?
    let classID: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let qualified: Bool
}
struct RoadsideSignDecision: Codable, Sendable {
    let candidateID: String
    let trackID: String?
    var status: String
    var reason: String
    var bandLeft: Double? = nil
    var bandRight: Double? = nil
    var roadAgeMs: Double? = nil
    var observations: Int = 0
    var distinctRoadFrames: Int = 0
    var shouldWithhold: Bool { status == "pending" || status == "outside" }
}

/// Additional admission predicate only; it does not change model scores or speed-source policy.
/// Clear outside observations are held immediately, avoiding a pre-confirmation false offer.
/// Unknown evidence always preserves the baseline. No waits, inference, or extra frame queues.
struct RoadsideSignFilter {
    /// Reuse the existing 1.5 s candidate burst only while this predicate alone
    /// is waiting. Confirmed exclusions and other admission failures cannot renew it.
    static func requestsCandidateBurst(_ decisions: [RoadsideSignDecision],
        qualifiedCandidateIDs: Set<String>, otherwiseWithheld: Set<String>) -> Bool {
        decisions.contains { $0.status == "pending" && qualifiedCandidateIDs.contains($0.candidateID)
            && !otherwiseWithheld.contains($0.candidateID) }
    }

    private struct History {
        var first: Double
        var last: Double
        var count: Int
        var lastRoad: Double
        var roadFrames: Int
        var lower: Double
        var upper: Double
        var classID: String
        var timedOut = false
        var confirmed = false
    }
    private var scopeID: String?
    private var history: [String: History] = [:]
    mutating func reset() { scopeID = nil; history.removeAll(keepingCapacity: true) }

    mutating func evaluate(frame: RoadsideSignFrame, geometry: RoadsideSignGeometry?,
                           observations: [RoadsideSignObservation]) -> [RoadsideSignDecision] {
        let key = "\(frame.scopeID)|\(frame.captureSessionID ?? "none")|\(frame.imageWidth)x\(frame.imageHeight):\(frame.rotationDegrees)|\(frame.calibrationRevision ?? "none")|\(frame.drivesOnLeft)"
        if scopeID != key { reset(); scopeID = key }
        let bounded = Array(observations.prefix(32))
        let active = Set(bounded.compactMap(\.trackID))
        history = history.filter { active.contains($0.key) }
        let invalid = invalidReason(frame: frame, geometry: geometry)
        if invalid != nil { history.removeAll(keepingCapacity: true) }
        return bounded.map { observation in
            var result = RoadsideSignDecision(candidateID: observation.candidateID, trackID: observation.trackID,
                status: "unknown", reason: invalid ?? "unqualified_observation")
            guard invalid == nil, let geometry, let now = frame.captureHostSeconds else { return result }
            result.roadAgeMs = (now - geometry.captureHostSeconds) * 1000
            guard observation.qualified, let track = observation.trackID else {
                if let track = observation.trackID { history.removeValue(forKey: track) }
                return result
            }
            guard [observation.x, observation.y, observation.width, observation.height].allSatisfy(\.isFinite),
                  observation.x >= 0, observation.y >= 0, observation.width > 0, observation.height > 0,
                  observation.x + observation.width <= 1.001, observation.y + observation.height <= 1.001 else {
                history.removeValue(forKey: track); result.reason = "invalid_sign_box"; return result
            }
            let centerX = observation.x + observation.width / 2
            // The classifier's town-face verification has already run. This preserves the
            // opposite-side town-exit exception, without bypassing any other live checks.
            if observation.classID == "city:end", (frame.drivesOnLeft ? centerX > 0.5 : centerX < 0.5) {
                history.removeValue(forKey: track)
                result.status = "inside"; result.reason = "opposite_side_town_exit"; return result
            }
            // Panel bottom is only an image-space sampling anchor, never a ground point.
            let panelBottom = observation.y + observation.height
            guard let edges = interpolate(geometry.rows, y: panelBottom) else {
                history.removeValue(forKey: track); result.reason = "edge_at_sign_row_unavailable"; return result
            }
            let span = edges.rightX - edges.leftX
            // Conservative image-space allowance; these margins are not a measured precision claim.
            let margin = max(0.035, span * 0.12)
            let lower = frame.drivesOnLeft ? edges.leftX - span * 0.65 - margin : edges.rightX - span * 0.15 - margin
            let upper = frame.drivesOnLeft ? edges.leftX + span * 0.15 + margin : edges.rightX + span * 0.65 + margin
            result.bandLeft = lower; result.bandRight = upper
            // Withhold only when the entire panel is beyond the padded band.
            let outside = observation.x + observation.width < lower || observation.x > upper
            if !outside {
                history.removeValue(forKey: track); result.status = "inside"; result.reason = "roadside_band_overlap"; return result
            }
            var h = history[track] ?? History(first: now, last: now, count: 0,
                lastRoad: geometry.captureHostSeconds, roadFrames: 0, lower: lower, upper: upper, classID: observation.classID)
            if h.classID != observation.classID || now < h.last || now - h.last > 0.5 {
                history.removeValue(forKey: track); result.reason = "track_discontinuity"; return result
            }
            if max(abs(lower - h.lower), abs(upper - h.upper)) > max(0.045, span * 0.25) {
                history.removeValue(forKey: track); result.reason = "unstable_road_edge"; return result
            }
            if h.timedOut { result.reason = "confirmation_deadline"; return result }
            // Repeated evaluation of one source frame cannot confirm a track.
            if h.count == 0 || now > h.last + 0.000001 {
                h.count += 1
                if h.roadFrames == 0 || geometry.captureHostSeconds > h.lastRoad + 0.000001 { h.roadFrames += 1 }
                h.last = now; h.lastRoad = geometry.captureHostSeconds; h.lower = lower; h.upper = upper
            }
            let duration = now - h.first
            if !h.confirmed && duration > 0.400001 {
                h.timedOut = true; history[track] = h; result.reason = "confirmation_deadline"; return result
            }
            h.confirmed = h.confirmed || (h.count >= 2 && h.roadFrames >= 2 && duration >= 0.2 - 0.000001)
            history[track] = h
            result.observations = h.count; result.distinctRoadFrames = h.roadFrames
            result.status = h.confirmed ? "outside" : "pending"
            result.reason = h.confirmed ? "persistent_outside_roadside_band" : "pending_outside_evidence"
            return result
        }
    }
    private func invalidReason(frame: RoadsideSignFrame, geometry: RoadsideSignGeometry?) -> String? {
        guard frame.roadContextReliable else { return "unreliable_road_context" }
        guard let geometry, geometry.reliable else { return "road_geometry_unavailable" }
        guard let session = frame.captureSessionID, session == geometry.captureSessionID,
              frame.imageWidth == geometry.imageWidth, frame.imageHeight == geometry.imageHeight,
              frame.rotationDegrees == geometry.rotationDegrees else { return "road_scope_mismatch" }
        guard let revision = frame.calibrationRevision, !revision.isEmpty, revision == geometry.calibrationRevision else {
            return "road_calibration_mismatch"
        }
        guard let now = frame.captureHostSeconds, now.isFinite, geometry.captureHostSeconds.isFinite,
              (0...0.35).contains(now - geometry.captureHostSeconds) else { return "road_geometry_stale_or_future" }
        guard geometry.rows.count >= 2, geometry.rows.count <= 256,
              geometry.rows.allSatisfy({ row in
                  [row.y, row.leftX, row.rightX].allSatisfy(\.isFinite) && (0...1).contains(row.y)
                    && row.leftX >= 0 && row.rightX <= 1 && row.rightX - row.leftX >= 0.025
              }) else { return "invalid_road_outline" }
        return nil
    }
    private func interpolate(_ rows: [RoadsideSignRoadRow], y: Double) -> RoadsideSignRoadRow? {
        // Bounded scan accepts either ascending or descending row order; no extrapolation.
        for (a,b) in zip(rows, rows.dropFirst()) where y >= min(a.y,b.y) && y <= max(a.y,b.y) && abs(b.y-a.y) > 0.000001 {
            let t = (y-a.y)/(b.y-a.y)
            return .init(y: y, leftX: a.leftX+t*(b.leftX-a.leftX), rightX: a.rightX+t*(b.rightX-a.rightX))
        }
        return nil
    }
}
