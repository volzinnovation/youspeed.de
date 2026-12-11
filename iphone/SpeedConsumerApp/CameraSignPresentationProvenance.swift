import Foundation

/// Capture provenance for the opt-in display measurement, never recognition authority.
struct CameraSignPresentationOrigin: Equatable, Sendable {
    let frameID: String
    let captureSessionID: String
    let captureHostSeconds: Double

    init?(frameID: String?, captureSessionID: String?, captureHostSeconds: Double?) {
        guard let frameID, !frameID.isEmpty, let captureSessionID, !captureSessionID.isEmpty,
              let captureHostSeconds, captureHostSeconds.isFinite, captureHostSeconds >= 0 else { return nil }
        self.frameID = frameID; self.captureSessionID = captureSessionID
        self.captureHostSeconds = captureHostSeconds
    }
}

/// Repeated detections cannot make an unchanged displayed sign appear younger.
struct CameraSignPresentationProvenance {
    static let enabled = ProcessInfo.processInfo.environment["YOUSPEED_VISIBLE_RESPONSE_PROBE"] == "1"
        && ProcessInfo.processInfo.environment["YOUSPEED_INTEL_ROAD_TIMINGS"] == "1"
    private(set) var identity: String?
    private(set) var origin: CameraSignPresentationOrigin?

    @discardableResult
    mutating func select(identity: String?, candidate: CameraSignPresentationOrigin?) -> Bool {
        guard self.identity != identity else { return false }
        self.identity = identity
        origin = identity == nil ? nil : candidate
        return true
    }

    func origin(inCaptureSession session: String?) -> CameraSignPresentationOrigin? {
        guard let origin, origin.captureSessionID == session else { return nil }
        return origin
    }
}
