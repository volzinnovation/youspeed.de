import Foundation

/// All geometry is normalized in the same upright camera image (top-left origin).
/// A changed capture session, image transform or calibration must change this key.
struct LaneDepartureContext: Equatable, Sendable {
    let sessionID: String
    let imageWidth: Int
    let imageHeight: Int
    let orientation: String
    let calibrationRevision: String
}

enum LaneDepartureBoundaryKind: String, Codable, Sendable {
    case egoLane = "ego_lane"
    case roadEnvelope = "road_envelope"
}

struct LaneDepartureBoundaries: Sendable {
    let leftX: Double
    let rightX: Double
    let rowY: Double
    /// Optional: structural road-mask outlines do not provide calibrated scores.
    let confidence: Double?
    let kind: LaneDepartureBoundaryKind
    /// True only with separately validated boundary identity and image geometry.
    /// A road mask, map corridor or visual calibration alone does not establish this.
    let verified: Bool
}

struct LaneDepartureFootprint: Sendable {
    let leftX: Double
    let rightX: Double
    let rowY: Double
    /// Requires a validated projection of the actual vehicle at the boundary row.
    let verified: Bool
}

struct LaneDepartureMotion: Sendable {
    /// Oldest timestamp used by these motion measurements; same clock as capture.
    let timeSeconds: Double
    let speedMetersPerSecond: Double
    let headingAccuracyDegrees: Double
    let turnRateDegreesPerSecond: Double
    let cameraStable: Bool
}

struct LaneDepartureSample: Sendable {
    let context: LaneDepartureContext
    /// Monotonic timestamps. Boundaries must be freshly observed at this capture.
    let captureTimeSeconds: Double
    let nowTimeSeconds: Double
    let boundaries: LaneDepartureBoundaries?
    let footprint: LaneDepartureFootprint?
    /// Calibrated camera reference at boundaries.rowY; never a vehicle footprint.
    let imageReferenceX: Double?
    let motion: LaneDepartureMotion?
}

enum LaneDepartureStatus: String, Codable, Sendable { case unknown, inside, candidate, departure }
enum LaneDepartureSide: String, Codable, Sendable { case left, right }
enum LaneDepartureBasis: String, Codable, Sendable {
    case unavailable
    case verifiedEgoLane = "verified_ego_lane"
    case verifiedRoadEdge = "verified_road_edge"
    case imageRoadEdge = "image_road_edge"
}

struct LaneDepartureEvaluation: Codable, Equatable, Sendable {
    let mode: String
    let status: LaneDepartureStatus
    let side: LaneDepartureSide?
    let basis: LaneDepartureBasis
    let reason: String
    /// Diagnostic event logging only. Never connect this flag to a driver alert.
    let shouldLogEvent: Bool
    let persistenceSeconds: Double
    let supportingFrames: Int
}

/// Pure, serial-use state machine. Thresholds are unvalidated diagnostic defaults;
/// this is not a driver-assistance warning system and computes no metric TLC.
final class LaneDepartureEvaluator {
    private var context: LaneDepartureContext?
    private var lastCapture: Double?
    private var previousBoundaries: LaneDepartureBoundaries?
    private var candidateSide: LaneDepartureSide?
    private var candidateBasis: LaneDepartureBasis?
    private var candidateStart: Double?
    private var candidateFrames = 0
    private var insideStart: Double?
    private var insideFrames = 0
    private var eventLatched = false
    private var lastEvent: Double?

    func reset() {
        context = nil
        lastCapture = nil
        clearEvidence()
        eventLatched = false
        lastEvent = nil
    }

    func evaluate(_ sample: LaneDepartureSample) -> LaneDepartureEvaluation {
        let time = sample.captureTimeSeconds
        guard time.isFinite, sample.nowTimeSeconds.isFinite,
              time >= 0, sample.nowTimeSeconds >= time else { return unknown("invalid_time") }
        guard sample.nowTimeSeconds - time <= 0.30 else { return unknown("stale_frame") }
        let key = sample.context
        guard !key.sessionID.isEmpty, key.imageWidth > 0, key.imageHeight > 0,
              !key.orientation.isEmpty, !key.calibrationRevision.isEmpty else { return unknown("invalid_context") }
        if let prior = context, prior != key {
            reset()
            context = key
            lastCapture = time
            return unknown("context_changed")
        }
        context = key
        if let prior = lastCapture {
            guard time > prior else { return unknown("timestamp_regression") }
            if time - prior > 0.35 { clearEvidence() }
        }
        lastCapture = time
        guard let motion = sample.motion else { return unknown("missing_motion") }
        guard motion.timeSeconds.isFinite, motion.timeSeconds >= 0,
              motion.timeSeconds <= time, motion.speedMetersPerSecond.isFinite,
              motion.headingAccuracyDegrees.isFinite, motion.turnRateDegreesPerSecond.isFinite else {
            return unknown("invalid_motion")
        }
        guard time - motion.timeSeconds <= 1.5 else { return unknown("stale_motion") }
        guard motion.speedMetersPerSecond >= 5, motion.speedMetersPerSecond <= 80 else { return unknown("speed_gate") }
        guard motion.headingAccuracyDegrees >= 0, motion.headingAccuracyDegrees <= 15 else { return unknown("heading_uncertain") }
        guard abs(motion.turnRateDegreesPerSecond) <= 8 else { return unknown("turning") }
        guard motion.cameraStable else { return unknown("camera_motion") }
        guard let bounds = sample.boundaries else { return unknown("missing_boundaries") }
        guard validUnit(bounds.leftX), validUnit(bounds.rightX), validUnit(bounds.rowY),
              bounds.rowY >= 0.5, bounds.rowY <= 0.98,
              bounds.rightX - bounds.leftX >= 0.10,
              bounds.confidence.map({ validUnit($0) }) ?? true else {
            return unknown("invalid_boundaries")
        }
        if let prior = previousBoundaries {
            if prior.kind != bounds.kind || prior.verified != bounds.verified {
                clearEvidence()
            } else if abs(prior.leftX - bounds.leftX) > 0.12 || abs(prior.rightX - bounds.rightX) > 0.12 ||
                        abs(prior.rowY - bounds.rowY) > 0.02 {
                let result = unknown("geometry_jump")
                previousBoundaries = bounds
                return result
            }
        }
        previousBoundaries = bounds
        let basis: LaneDepartureBasis
        let side: LaneDepartureSide?
        let clearInside: Bool
        if bounds.verified, let footprint = sample.footprint, footprint.verified {
            guard let confidence = bounds.confidence, confidence >= 0.7 else { return unknown("low_boundary_confidence") }
            guard validUnit(footprint.leftX), validUnit(footprint.rightX), validUnit(footprint.rowY),
                  footprint.leftX < footprint.rightX,
                  abs(footprint.rowY - bounds.rowY) <= 0.01,
                  footprint.rightX - footprint.leftX < bounds.rightX - bounds.leftX else {
                return unknown("invalid_footprint")
            }
            basis = bounds.kind == .egoLane ? .verifiedEgoLane : .verifiedRoadEdge
            let left = footprint.leftX < bounds.leftX - 0.01
            let right = footprint.rightX > bounds.rightX + 0.01
            guard !(left && right) else { return unknown("ambiguous_sides") }
            side = left ? .left : (right ? .right : nil)
            clearInside = footprint.leftX >= bounds.leftX + 0.02 && footprint.rightX <= bounds.rightX - 0.02
        } else {
            // An unverified ego-lane hypothesis cannot be substituted with a road mask.
            guard bounds.kind == .roadEnvelope else { return unknown("unverified_ego_lane") }
            guard let reference = sample.imageReferenceX, validUnit(reference) else { return unknown("missing_image_reference") }
            basis = .imageRoadEdge
            let margin = 0.05 * (bounds.rightX - bounds.leftX)
            side = reference <= bounds.leftX + margin ? .left : (reference >= bounds.rightX - margin ? .right : nil)
            clearInside = reference >= bounds.leftX + 2 * margin && reference <= bounds.rightX - 2 * margin
        }
        guard let side else {
            clearCandidate()
            if clearInside {
                if insideStart == nil { insideStart = time }
                insideFrames += 1
                if time - (insideStart ?? time) + 1e-9 >= 0.5, insideFrames >= 3 { eventLatched = false }
                return result(status: basis == .imageRoadEdge ? .unknown : .inside, basis: basis,
                              reason: basis == .imageRoadEdge ? "image_reference_within_road" : "footprint_inside")
            }
            insideStart = nil
            insideFrames = 0
            return result(status: .unknown, basis: basis, reason: "boundary_margin_uncertain")
        }
        insideStart = nil
        insideFrames = 0
        if candidateSide != side || candidateBasis != basis {
            clearCandidate()
            candidateSide = side
            candidateBasis = basis
            candidateStart = time
        }
        candidateFrames += 1
        let elapsed = time - (candidateStart ?? time)
        let persistent = candidateFrames >= 4 && elapsed + 1e-9 >= 0.6
        let cooldownOver = lastEvent.map { time - $0 + 1e-9 >= 5 } ?? true
        let emit = persistent && !eventLatched && cooldownOver
        var reason = basis == .imageRoadEdge ? "image_edge_candidate" : "footprint_crossing_candidate"
        if persistent {
            reason = basis == .imageRoadEdge ? "image_edge_persistent" : "verified_boundary_crossing"
            if eventLatched { reason = "episode_latched" }
            else if !cooldownOver { reason = "cooldown" }
        }
        if emit {
            eventLatched = true
            lastEvent = time
        }
        return result(status: persistent && basis != .imageRoadEdge ? .departure : .candidate,
                      side: side, basis: basis, reason: reason, emit: emit,
                      duration: elapsed, frames: candidateFrames)
    }

    private func validUnit(_ value: Double) -> Bool { value.isFinite && value >= 0 && value <= 1 }

    private func clearCandidate() {
        candidateSide = nil
        candidateBasis = nil
        candidateStart = nil
        candidateFrames = 0
    }

    private func clearEvidence() {
        clearCandidate()
        insideStart = nil
        insideFrames = 0
        previousBoundaries = nil
    }

    private func unknown(_ reason: String) -> LaneDepartureEvaluation {
        // Dropouts break persistence but cannot rearm an already logged episode.
        clearEvidence()
        return result(status: .unknown, reason: reason)
    }

    private func result(status: LaneDepartureStatus, side: LaneDepartureSide? = nil,
                        basis: LaneDepartureBasis = .unavailable, reason: String,
                        emit: Bool = false, duration: Double = 0, frames: Int = 0) -> LaneDepartureEvaluation {
        LaneDepartureEvaluation(mode: "silent_diagnostic", status: status, side: side, basis: basis,
                                reason: reason, shouldLogEvent: emit, persistenceSeconds: duration, supportingFrames: frames)
    }
}
