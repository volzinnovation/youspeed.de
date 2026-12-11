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
    var guidanceSource: String? = nil
    var trajectory: String? = nil
    var outwardDelta: Double? = nil
    var verticalDelta: Double? = nil
    var scaleGrowth: Double? = nil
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
    private struct GuideSample {
        let t, x, y, scale, relativeX: Double
    }
    private struct GuideHistory {
        var classID: String
        var side: Double
        var anchor: Double
        var samples: [GuideSample] = []
        var admitted = false
        var outsideSince: Double? = nil
        var outsideCount = 0
    }
    private var guidedHistory: [String: GuideHistory] = [:]
    mutating func reset() {
        scopeID = nil; history.removeAll(keepingCapacity: true)
        guidedHistory.removeAll(keepingCapacity: true)
    }

    mutating func evaluate(frame: RoadsideSignFrame, geometry: RoadsideSignGeometry?,
                           observations: [RoadsideSignObservation], guidance: RoadsideSignGuidance? = nil) -> [RoadsideSignDecision] {
        let key = "\(frame.scopeID)|\(frame.captureSessionID ?? "none")|\(frame.imageWidth)x\(frame.imageHeight):\(frame.rotationDegrees)|\(frame.calibrationRevision ?? "none")|\(frame.drivesOnLeft)"
        if scopeID != key { reset(); scopeID = key }
        let bounded = Array(observations.prefix(32))
        let active = Set(bounded.compactMap(\.trackID))
        history = history.filter { active.contains($0.key) }
        // A single missed detection is not track destruction. Physical IDs and
        // the bounded TTL permit short occlusions without borrowing another sign.
        if let now = frame.captureHostSeconds, now.isFinite {
            guidedHistory = guidedHistory.filter { _, h in
                h.samples.last.map { now >= $0.t && now-$0.t <= 0.5 } == true
            }
        } else { guidedHistory.removeAll(keepingCapacity:true) }
        if let guidance {
            history.removeAll(keepingCapacity: true)
            return evaluateGuided(frame: frame, guidance: guidance, observations: bounded)
        }
        guidedHistory.removeAll(keepingCapacity: true)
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
    /// Acquire near a shoulder, then retain that same physical panel through its
    /// outward approach. Position and motion are evidence, not a proof of legal
    /// applicability. A right/up/growing side-street zone must not acquire merely
    /// because it is somewhere on the right. No extra wait for compatible signs.
    private mutating func evaluateGuided(frame: RoadsideSignFrame, guidance g: RoadsideSignGuidance,
                                        observations: [RoadsideSignObservation]) -> [RoadsideSignDecision] {
        guard let now = frame.captureHostSeconds, now.isFinite, frame.captureSessionID != nil,
              [g.leftAnchorX,g.rightAnchorX,g.horizonY,g.detectorTop,g.detectorBottom,g.detectorLeft,g.detectorRight].allSatisfy(\.isFinite),
              g.leftAnchorX >= 0, g.rightAnchorX <= 1, g.leftAnchorX < g.rightAnchorX,
              g.detectorTop >= 0, g.detectorBottom <= 1, g.detectorTop < g.detectorBottom,
              g.detectorLeft >= 0, g.detectorRight <= 1, g.detectorLeft < g.detectorRight else {
            guidedHistory.removeAll(keepingCapacity:true)
            return observations.map { .init(candidateID:$0.candidateID,trackID:$0.trackID,
                status:"unknown",reason:"image_guidance_unavailable") }
        }
        return observations.map { o in
            var d = RoadsideSignDecision(candidateID:o.candidateID,trackID:o.trackID,
                status:"unknown",reason:"unqualified_observation",guidanceSource:g.source)
            guard o.qualified, let track = o.trackID else {
                if let track = o.trackID { guidedHistory.removeValue(forKey:track) }
                return d
            }
            guard [o.x,o.y,o.width,o.height].allSatisfy(\.isFinite), o.x >= 0, o.y >= 0,
                  o.width > 0, o.height > 0, o.x+o.width <= 1.001, o.y+o.height <= 1.001 else {
                guidedHistory.removeValue(forKey:track); d.reason="invalid_sign_box"; return d
            }
            let x = o.x+o.width/2, y = o.y+o.height/2
            // The one live D4 window is explicitly right-only, including town exits.
            // Legacy country-aware filtering remains separate for non-guided callers.
            let side = 1.0
            let anchor = g.rightAnchorX
            let outward = (o.classID == "city:end" ? 0.18 : 0.08) + min(0.08,o.width)
            let inward = 0.06
            let lower = side > 0 ? anchor-inward : anchor-outward
            let upper = side > 0 ? anchor+outward : anchor+inward
            d.bandLeft=lower; d.bandRight=upper
            var h = guidedHistory[track] ?? GuideHistory(classID:o.classID,side:side,anchor:anchor)
            if h.classID != o.classID || h.side != side || h.samples.last.map({ now < $0.t || now-$0.t > 0.5 }) == true {
                h = GuideHistory(classID:o.classID,side:side,anchor:anchor)
            }
            let sample = GuideSample(t:now,x:x,y:y,scale:sqrt(o.width*o.height),relativeX:side*(x-anchor))
            let previous = h.samples.last
            let first = h.samples.first
            if let first {
                d.outwardDelta=side*(sample.x-first.x)
                d.verticalDelta=y-first.y
                d.scaleGrowth=sample.scale/first.scale
                d.trajectory = d.outwardDelta! >= 0.005 && d.scaleGrowth! >= 1.02 ? "outward_growing"
                    : d.outwardDelta! < -0.02 ? "inward_or_turning" : "limited_motion"
            } else { d.trajectory="acquiring" }
            let visibleInWindow = o.y+o.height >= g.detectorTop && o.y <= g.detectorBottom
                && o.x+o.width >= g.detectorLeft && o.x <= g.detectorRight
            let acquisition = visibleInWindow && x >= lower && x <= upper
            // Retention cannot create ownership: only a previously admitted panel
            // may travel out of the acquisition band. Pitch/grade need not give dy<0.
            let continuing = visibleInWindow && h.admitted && previous.map { p in
                now-p.t <= 0.5 && side*(x-h.anchor) >= -inward
                    && side*(x-p.x) >= -0.06
                    && abs(y-p.y) <= 0.20 && sample.scale/p.scale >= 0.70
            } == true
            let fresh = previous.map { now > $0.t+0.000001 } ?? true
            if fresh { h.samples.append(sample); h.samples=Array(h.samples.suffix(6)) }
            if acquisition || continuing {
                h.admitted=true; h.outsideSince=nil; h.outsideCount=0
                d.status="inside"; d.reason=acquisition ? "roadside_acquisition_band" : "retained_outward_approach"
            } else {
                h.admitted=false
                if h.outsideSince == nil { h.outsideSince=now }
                if fresh { h.outsideCount += 1 }
                let confirmed = h.outsideCount >= 2 && now-h.outsideSince! >= 0.2-0.000001
                d.status=confirmed ? "outside" : "pending"
                d.reason=confirmed ? "persistent_outside_acquisition_band" : "pending_outside_acquisition_band"
                // No confirmation timeout may turn a still-incompatible panel into
                // an eligible sign. Pending scheduling remains the existing bounded burst.
            }
            d.observations=h.samples.count
            if guidedHistory[track] == nil, guidedHistory.count >= 32,
               let oldest = guidedHistory.min(by: { ($0.value.samples.last?.t ?? -.infinity) < ($1.value.samples.last?.t ?? -.infinity) })?.key {
                guidedHistory.removeValue(forKey:oldest)
            }
            guidedHistory[track]=h
            return d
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


/// Image-space acquisition guides, not a metric reconstruction or road ownership proof.
/// The same immutable snapshot selects the one detector input and evaluates its proposals.
struct RoadsideSignGuidance: Equatable, Sendable {
    let leftAnchorX: Double
    let rightAnchorX: Double
    let horizonY: Double
    let roadBottomY: Double
    let source: String
    let detectorTop: Double
    let detectorBottom: Double
    var detectorLeft: Double = 896.0 / 1920.0
    var detectorRight: Double = 1

    /// One native-size square at the lower right of a FullHD analysis image.
    /// Larger source images use the equivalent normalized crop, not a second pass.
    static func defaultWindow(width: Int, height: Int) -> (left: Double, top: Double, right: Double, bottom: Double) {
        let w = Double(max(1, width)), h = Double(max(1, height))
        let side = min(w, h, 1024 * max(w, h) / 1920)
        return (1-side/w, 1-side/h, 1, 1)
    }

    static func resolve(frame: RoadsideSignFrame, calibration: VisualRoadCalibration?,
                        geometry: RoadsideSignGeometry?) -> Self? {
        guard frame.imageWidth > 0, frame.imageHeight > 0, [0,90,180,270].contains(frame.rotationDegrees) else { return nil }
        if let c = calibration {
            guard c.isValid, c.revision == frame.calibrationRevision,
                  abs(Double(c.imageWidth)/Double(c.imageHeight) - Double(frame.imageWidth)/Double(frame.imageHeight)) < 0.015 else { return nil }
        } else if frame.calibrationRevision != nil { return nil }
        let c = calibration
        var left = c?.leftTopX ?? 0.46
        var right = c?.rightTopX ?? 0.54
        var horizon = c?.horizonY ?? 0.42
        let bottom = c?.roadBottomY ?? VisualRoadCalibration.defaultRoadBottomY
        var source = c == nil ? "default" : "calibration"
        if let g = geometry, let now = frame.captureHostSeconds, now.isFinite,
           g.reliable, g.captureHostSeconds.isFinite, (0...0.35).contains(now-g.captureHostSeconds),
           g.captureSessionID == frame.captureSessionID, g.imageWidth == frame.imageWidth,
           g.imageHeight == frame.imageHeight, g.rotationDegrees == frame.rotationDegrees,
           g.calibrationRevision == (frame.calibrationRevision ?? "default"),
           (6...256).contains(g.rows.count), g.rows.allSatisfy({ row in
               [row.y,row.leftX,row.rightX].allSatisfy(\.isFinite) && (0...1).contains(row.y)
               && row.leftX >= 0 && row.rightX <= 1 && row.rightX > row.leftX
           }) {
            // A narrow horizon tip must not invalidate all usable nearby rows.
            let usable = g.rows.filter { $0.rightX-$0.leftX >= 0.025 && $0.rightX-$0.leftX <= 0.70 }
                .sorted { $0.y < $1.y }
            if usable.count >= 6, let first = usable.first {
                let top = Array(usable.prefix(3))
                // Avoid combining fragments separated by a large image-space gap.
                if top.count == 3 && top.last!.y-first.y <= 0.075 {
                    left = top.map(\.leftX).sorted()[1]
                    right = top.map(\.rightX).sorted()[1]
                    horizon = max(horizon, first.y)
                    source = "lane"
                }
            }
        }
        guard left < right, horizon < bottom else { return nil }
        let fallback = defaultWindow(width: frame.imageWidth, height: frame.imageHeight)
        // Keep the true right image edge visible through an acquired sign's exit.
        // Calibration/lane guidance only removes source pixels; D4's tensor stays 1024.
        let guided = source != "default"
        let cropLeft = guided ? max(fallback.left, min(0.80, right-0.12)) : fallback.left
        // The first visible road row may be an occluded near-field fragment, not
        // the horizon. Bound its downward influence so an approaching sign is not
        // cut away simply because the road mask starts lower in this frame.
        let cropHorizon = min(horizon, (c?.horizonY ?? 0.42)+0.10)
        let cropTop = guided ? max(fallback.top, cropHorizon-0.30) : fallback.top
        let cropBottom = guided ? bottom : fallback.bottom
        let validCrop = cropLeft < 1 && cropTop < cropBottom
        return .init(leftAnchorX:left,rightAnchorX:right,horizonY:horizon,roadBottomY:bottom,
            source:source,detectorTop:validCrop ? cropTop : fallback.top,
            detectorBottom:validCrop ? cropBottom : fallback.bottom,
            detectorLeft:validCrop ? cropLeft : fallback.left,detectorRight:1)
    }
}
