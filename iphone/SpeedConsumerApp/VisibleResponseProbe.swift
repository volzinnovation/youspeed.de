import CoreMedia
import CoreVideo
import OSLog
import ReplayKit
import SwiftUI
import UIKit

/// Opt-in measurement of pixels in ReplayKit samples. This does not measure panel
/// scanout. ReplayKit PTS is retained in its native clock, never assumed host time.
final class VisibleResponseProbe: @unchecked Sendable {
    static let shared = VisibleResponseProbe()
    static let enabled = ProcessInfo.processInfo.environment["YOUSPEED_VISIBLE_RESPONSE_PROBE"] == "1"
        && ProcessInfo.processInfo.environment["YOUSPEED_INTEL_ROAD_TIMINGS"] == "1"
    static let markerSize = CGSize(width: 164, height: 12)
    private static let logger = Logger(subsystem: "de.youspeed.SpeedConsumer", category: "visible-response")
    private let runID = UUID().uuidString
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "de.youspeed.visible-response-probe", qos: .utility)
    private let decoding = DispatchSemaphore(value: 1)
    private var nextToken = 1
    private var records: [Int: Record] = [:]
    private var current: [String: Int] = [:]
    private var regions: [String: CGRect] = [:]
    private var sampleIndex = 0
    private var lastCallback: Double?
    private var lastPTS: Double?
    @MainActor private var wantsCapture = false
    @MainActor private var state = State.idle
    private enum State { case idle, starting, running, stopping, failed }

    private struct Record {
        let token: Int
        let viewID: String
        let surface: String
        let frameID: String
        let sessionID: String
        let capture: Double
        let submitted: Double
        var observed = false
        var superseded = false
        var fields: [String: Any] {
            ["token": token, "surface": surface, "frameID": frameID,
             "captureSessionID": sessionID, "captureHostSeconds": capture,
             "submittedHostSeconds": submitted]
        }
    }

    static func hostTime() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }

    @MainActor func setPreviewActive(_ active: Bool) {
        guard Self.enabled else { return }
        wantsCapture = active
        if active, state == .idle { start() }
        else if !active, state == .running { stop() }
    }

    @MainActor private func start() {
        guard state == .idle else { return }
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable, !recorder.isRecording else {
            state = .failed
            log("capture_failed", ["reason": recorder.isRecording ? "recorder_already_active" : "recorder_unavailable"])
            return
        }
        state = .starting
        recorder.isMicrophoneEnabled = false
        recorder.isCameraEnabled = false
        log("start_requested", ["permissionMayBeRequired": true, "microphoneEnabled": false,
                                "cameraOverlayEnabled": false, "fullScreenStorage": false])
        recorder.startCapture(handler: { [weak self] sample, type, error in
            guard let self else { return }
            let callback = Self.hostTime()
            if let error {
                self.log("capture_failed", ["reason": "capture_callback", "errorCode": (error as NSError).code])
                self.finishPending(reason: "capture_failed")
                Task { @MainActor in
                    self.wantsCapture = false
                    self.state = .failed
                    if RPScreenRecorder.shared().isRecording {
                        RPScreenRecorder.shared().stopCapture { _ in }
                    }
                }
                return
            }
            guard type == .video else { return }
            guard self.decoding.wait(timeout: .now()) == .success else {
                self.log("screen_sample_skipped", ["reason": "decoder_busy", "callbackHostSeconds": callback])
                return
            }
            self.queue.async {
                defer { self.decoding.signal() }
                autoreleasepool { self.inspect(sample, callback: callback) }
            }
        }, completionHandler: { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                guard self.state == .starting else { return }
                if let error {
                    self.state = .failed
                    self.log("capture_failed", ["reason": "start_failed_or_permission_denied", "errorCode": (error as NSError).code])
                    self.finishPending(reason: "capture_failed")
                } else {
                    self.state = .running
                    self.log("capture_started", [:])
                    if !self.wantsCapture { self.stop() }
                }
            }
        })
    }

    @MainActor private func stop() {
        guard state == .running else { return }
        state = .stopping
        RPScreenRecorder.shared().stopCapture { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.log("capture_stopped", ["errorCode": (error as NSError?)?.code ?? 0])
                self.finishPending(reason: "capture_stopped")
                self.state = error == nil ? .idle : .failed
                if self.wantsCapture, self.state == .idle { self.start() }
            }
        }
    }

    @MainActor func token(viewID: String, surface: String, frameID: String,
                          captureSessionID: String, captureHostSeconds: Double) -> Int? {
        guard Self.enabled, captureHostSeconds.isFinite, captureHostSeconds >= 0 else { return nil }
        let now = Self.hostTime()
        guard captureHostSeconds <= now else { return nil }
        lock.lock()
        if let prior = current[viewID], let record = records[prior], record.frameID == frameID,
           record.sessionID == captureSessionID, record.capture == captureHostSeconds {
            lock.unlock()
            return prior
        }
        let token = nextToken
        guard token <= 0xFFFFFF else { lock.unlock(); log("capture_failed", ["reason": "token_exhausted"]); return nil }
        nextToken += 1
        var priorRecord: Record?
        if let prior = current[viewID], var record = records[prior] {
            record.superseded = true
            records[prior] = record
            priorRecord = record
        }
        let record = Record(token: token, viewID: viewID, surface: surface, frameID: frameID,
                            sessionID: captureSessionID, capture: captureHostSeconds, submitted: now)
        records[token] = record
        current[viewID] = token
        let evicted = expireLocked(now: now)
        lock.unlock()
        if let priorRecord { log("marker_superseded", priorRecord.fields.merging(["replacementToken": token, "alreadyObserved": priorRecord.observed]) { _, new in new }) }
        for expired in evicted where !expired.observed { log("marker_missed", expired.fields.merging(["reason": "expired_or_bounded"]) { _, new in new }) }
        log("marker_submitted", record.fields.merging(["submissionKind": "layer_state_update"]) { _, new in new })
        return token
    }

    @MainActor func setRegion(viewID: String, rect: CGRect?) {
        guard Self.enabled else { return }
        lock.lock()
        regions[viewID] = rect
        lock.unlock()
    }

    @MainActor func hide(viewID: String) {
        guard Self.enabled else { return }
        lock.lock()
        regions.removeValue(forKey: viewID)
        let token = current.removeValue(forKey: viewID)
        if let token, var record = records[token] {
            record.superseded = true
            records[token] = record
        }
        lock.unlock()
    }

    private func expireLocked(now: Double) -> [Record] {
        var expired: [Record] = []
        let ordered = records.values.sorted { $0.token < $1.token }
        let overflow = max(0, ordered.count - 2048)
        for (index, record) in ordered.enumerated() {
            // A persistent visible sign may retain one token for the whole run.
            let isCurrent = current[record.viewID] == record.token
            if index < overflow || (!isCurrent && now - record.submitted > 2) {
                expired.append(record)
                records.removeValue(forKey: record.token)
            }
        }
        return expired
    }

    private func finishPending(reason: String) {
        lock.lock()
        let pending = records.values.filter { !$0.observed }
        records.removeAll()
        current.removeAll()
        lock.unlock()
        for record in pending { log("marker_missed", record.fields.merging(["reason": reason]) { _, new in new }) }
    }

    private func inspect(_ sample: CMSampleBuffer, callback: Double) {
        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        let callbackInterval = lastCallback.map { (callback - $0) * 1000 }
        let ptsInterval = lastPTS.map { (pts - $0) * 1000 }
        lastCallback = callback
        if pts.isFinite { lastPTS = pts }
        sampleIndex += 1
        guard let pixel = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else {
            log("screen_sample_skipped", ["reason": "unreadable_pixels", "sampleIndex": sampleIndex])
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        let width = CVPixelBufferGetWidth(pixel), height = CVPixelBufferGetHeight(pixel)
        let format = CVPixelBufferGetPixelFormatType(pixel)
        let planar = CVPixelBufferIsPlanar(pixel)
        let supported = format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_32ARGB ||
            format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard supported, let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pixel, 0) : CVPixelBufferGetBaseAddress(pixel) else {
            log("screen_sample_skipped", ["reason": "unsupported_pixel_format", "pixelFormat": format, "sampleIndex": sampleIndex])
            return
        }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(pixel, 0) : CVPixelBufferGetBytesPerRow(pixel)
        func luminance(_ point: CGPoint, rotation: Int) -> Int? {
            let x: CGFloat, y: CGFloat
            switch rotation {
            case 1: x = 1 - point.y; y = point.x
            case 2: x = 1 - point.x; y = 1 - point.y
            case 3: x = point.y; y = 1 - point.x
            default: x = point.x; y = point.y
            }
            guard x >= 0, x < 1, y >= 0, y < 1 else { return nil }
            let offset = Int(y * CGFloat(height)) * stride + Int(x * CGFloat(width)) * (planar ? 1 : 4)
            if planar { return Int(bytes[offset]) }
            let start = format == kCVPixelFormatType_32ARGB ? offset + 1 : offset
            return (Int(bytes[start]) + Int(bytes[start + 1]) + Int(bytes[start + 2])) / 3
        }
        lock.lock()
        let rois = regions
        let known = Set(records.keys)
        lock.unlock()
        var observed = Set<Int>()
        for (_, rect) in rois {
            for rotation in 0...3 {
                var word: UInt64 = 0
                var valid = true
                for bit in 0..<40 {
                    let fraction = (2 + (CGFloat(bit) + 0.5) * 4) / Self.markerSize.width
                    let point = CGPoint(x: rect.minX + fraction * rect.width, y: rect.midY)
                    guard let luma = luminance(point, rotation: rotation), luma <= 75 || luma >= 180 else { valid = false; break }
                    word = (word << 1) | (luma >= 180 ? 1 : 0)
                }
                guard valid, let token = Self.decode(word), known.contains(token) else { continue }
                observed.insert(token)
                break
            }
        }
        lock.lock()
        var first: [Record] = []
        for token in observed {
            if var record = records[token], !record.observed {
                record.observed = true
                records[token] = record
                first.append(record)
            }
        }
        let expired = expireLocked(now: callback)
        lock.unlock()
        var sampleFields: [String: Any] = ["sampleIndex": sampleIndex, "callbackHostSeconds": callback,
            "samplePTSSeconds": pts.isFinite ? pts : NSNull(),
            "callbackIntervalMs": callbackInterval as Any? ?? NSNull(),
            "samplePTSIntervalMs": ptsInterval?.isFinite == true ? ptsInterval! : NSNull(),
            "width": width, "height": height, "pixelFormat": format, "observedTokens": observed.sorted()]
        log("screen_sample", sampleFields)
        sampleFields["observationKind"] = "screen_composited_pixels"
        sampleFields["physicalScanoutMeasured"] = false
        sampleFields["samplePTSClockMapped"] = false
        for record in first {
            var fields = sampleFields.merging(record.fields) { _, value in value }
            fields["captureToScreenSampleReceiptUpperBoundMs"] = (callback - record.capture) * 1000
            fields["wasSuperseded"] = record.superseded
            log("marker_observed", fields)
        }
        for record in expired where !record.observed { log("marker_missed", record.fields.merging(["reason": "expired_or_bounded"]) { _, new in new }) }
    }

    static func code(_ token: Int) -> UInt64 {
        let checksum = ((token >> 16) ^ (token >> 8) ^ token ^ 0xA7) & 0xFF
        return (UInt64(0xD3) << 32) | (UInt64(token & 0xFFFFFF) << 8) | UInt64(checksum)
    }

    static func decode(_ word: UInt64) -> Int? {
        guard word >> 32 == 0xD3 else { return nil }
        let token = Int((word >> 8) & 0xFFFFFF)
        return token > 0 && code(token) == word ? token : nil
    }

    private func log(_ event: String, _ fields: [String: Any]) {
        guard Self.enabled else { return }
        var payload = fields
        payload["schemaVersion"] = 1
        payload["runID"] = runID
        payload["event"] = event
        payload["loggedHostSeconds"] = Self.hostTime()
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        Self.logger.notice("visible_response_v1=\(text, privacy: .public)")
    }
}

/// White/black cells are layer contents in the same transaction as the measured UI.
/// No images or screen recordings are written to disk by the probe.
final class VisibleResponseMarkerView: UIView {
    private let viewID = UUID().uuidString
    private let whiteCells = CAShapeLayer()
    private var token: Int?
    override var intrinsicContentSize: CGSize { VisibleResponseProbe.markerSize }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .black
        whiteCells.fillColor = UIColor.white.cgColor
        whiteCells.shouldRasterize = false
        layer.addSublayer(whiteCells)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(surface: String, frameID: String, captureSessionID: String, captureHostSeconds: Double) {
        guard let next = VisibleResponseProbe.shared.token(viewID: viewID, surface: surface, frameID: frameID,
            captureSessionID: captureSessionID, captureHostSeconds: captureHostSeconds) else { hideMarker(); return }
        isHidden = false
        if token != next { token = next; updateCells() }
        updateRegion()
    }

    func hideMarker() {
        isHidden = true
        token = nil
        VisibleResponseProbe.shared.hide(viewID: viewID)
    }

    private func updateCells() {
        guard let token else { return }
        let word = VisibleResponseProbe.code(token)
        let path = CGMutablePath()
        let scaleX = bounds.width / VisibleResponseProbe.markerSize.width
        for bit in 0..<40 where word & (UInt64(1) << (39 - bit)) != 0 {
            path.addRect(CGRect(x: (2 + CGFloat(bit) * 4) * scaleX, y: 1,
                                width: 4 * scaleX, height: max(0, bounds.height - 2)))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        whiteCells.frame = bounds
        whiteCells.path = path
        CATransaction.commit()
    }

    private func updateRegion() {
        guard !isHidden, let window, !bounds.isEmpty, window.bounds.width > 0, window.bounds.height > 0 else {
            VisibleResponseProbe.shared.setRegion(viewID: viewID, rect: nil)
            return
        }
        let rect = convert(bounds, to: window)
        let normalized = CGRect(x: rect.minX / window.bounds.width, y: rect.minY / window.bounds.height,
                                width: rect.width / window.bounds.width, height: rect.height / window.bounds.height)
        VisibleResponseProbe.shared.setRegion(viewID: viewID, rect: normalized)
    }

    override func layoutSubviews() { super.layoutSubviews(); updateCells(); updateRegion() }
    override func didMoveToWindow() { super.didMoveToWindow(); updateRegion() }
}

struct VisibleResponseMarker: UIViewRepresentable {
    let surface: String
    let frameID: String
    let captureSessionID: String
    let captureHostSeconds: Double

    func makeUIView(context: Context) -> VisibleResponseMarkerView {
        VisibleResponseMarkerView(frame: CGRect(origin: .zero, size: VisibleResponseProbe.markerSize))
    }
    func updateUIView(_ view: VisibleResponseMarkerView, context: Context) {
        view.update(surface: surface, frameID: frameID, captureSessionID: captureSessionID, captureHostSeconds: captureHostSeconds)
    }
    static func dismantleUIView(_ view: VisibleResponseMarkerView, coordinator: Void) { view.hideMarker() }
}
