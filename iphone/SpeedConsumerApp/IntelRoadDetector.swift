import AVFoundation
import CoreImage
import CoreML
import CoreVideo
import ImageIO
import OSLog

final class IntelRoadDetector {
    static let width = IntelRoadCrop.width
    static let height = IntelRoadCrop.height
    static let budgetSeconds = 0.2
    private let model: MLModel
    private let input: CVPixelBuffer
    private let features: MLDictionaryFeatureProvider
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0))

    init(bundle: Bundle = .main, computeUnits: MLComputeUnits = .all) throws {
        guard let url = bundle.url(forResource: "IntelRoad", withExtension: "mlmodelc", subdirectory: "RoadAreaModels") else {
            throw DetectorError.missingModel
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        model = try MLModel(contentsOf: url, configuration: configuration)
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_32BGRA, attributes, &buffer)
                == kCVReturnSuccess, let buffer else { throw DetectorError.invalidInput }
        input = buffer
        features = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)])
    }

    /// Call on the same serial executor for every frame because the input buffer is reused.
    func overlay(in source: CIImage, orientation: CGImagePropertyOrientation,
                 calibration: VisualRoadCalibration?) throws -> IntelRoadOverlay? {
        let upright = source.oriented(orientation)
        let extent = upright.extent
        guard extent.width > 0, extent.height > 0 else { throw DetectorError.invalidInput }
        let crop = IntelRoadCrop(sourceSize: extent.size, horizon: calibration?.horizonY ?? 0.42,
                                 roadBottomY: calibration?.roadBottomY ?? VisualRoadCalibration.defaultRoadBottomY)
        let bounds = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        var fitted = upright.transformed(by: CGAffineTransform(scaleX: crop.scale, y: crop.scale)
            .translatedBy(x: -extent.minX, y: crop.bottomTranslation / crop.scale - extent.minY))
        if crop.scaledHeight < bounds.height { fitted = fitted.composited(over: black) }
        context.render(fitted, to: input, bounds: bounds, colorSpace: colorSpace)
        let prediction = try model.prediction(from: features)
        guard let masks = prediction.featureValue(for: "roadAndPaint")?.multiArrayValue,
              masks.shape.map(\.intValue) == [1, 2, Self.height, Self.width],
              masks.dataType == .float16 else { throw DetectorError.invalidOutput }

        guard CVPixelBufferLockBaseAddress(input, .readOnly) == kCVReturnSuccess else {
            throw DetectorError.invalidInput
        }
        defer { CVPixelBufferUnlockBaseAddress(input, .readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddress(input)?.assumingMemoryBound(to: UInt8.self) else {
            throw DetectorError.invalidInput
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(input)

        let strides = masks.strides.map(\.intValue)
        return masks.withUnsafeBufferPointer(ofType: Float16.self) { values in
            let rowStride = strides[2], columnStride = strides[3], paintOffset = strides[1]
            guard let outline = RoadMaskOutline.trace(width: Self.width, height: Self.height, imageRows: crop.roadRows,
                lowerCleanupStartY: crop.lowerCleanupStartY,
                isRoad: { x, y in values[y * rowStride + x * columnStride] > 0 }) else { return nil }

            let markings = IntelRoadOverlay.centerMarkings(in: outline, width: Self.width, height: Self.height) { x, y in
                let probability = Double(values[paintOffset + y * rowStride + x * columnStride])
                guard probability >= 0.52 else { return false }
                let pixel = pixels + y * bytesPerRow + x * 4
                var nearby: [Double] = []
                for offset in [-16, -12, -8, 8, 12, 16] {
                    let column = x + offset
                    guard (0..<Self.width).contains(column),
                          values[y * rowStride + column * columnStride] > 0,
                          values[paintOffset + y * rowStride + column * columnStride] < 0.35 else { continue }
                    let other = pixels + y * bytesPerRow + column * 4
                    nearby.append(IntelPaintContrast.luma(red:Int(other[2]),green:Int(other[1]),blue:Int(other[0])))
                }
                return IntelPaintContrast.qualifies(probability:probability,red:Int(pixel[2]),green:Int(pixel[1]),blue:Int(pixel[0]),adjacentRoadLuma:nearby)
            }
            return IntelRoadOverlay(outline: RoadMaskOutline(rows: outline.rows.map {
                .init(left: crop.sourcePoint($0.left), right: crop.sourcePoint($0.right))
            }), centerMarkings: markings.map { $0.map(crop.sourcePoint) })
        }
    }

    private enum DetectorError: Error { case missingModel, invalidInput, invalidOutput }
}

struct IntelRoadPreviewFrame {
    let overlay: IntelRoadOverlay?
    let captureSessionID: String
    let captureHostSeconds: Double
    let completedHostSeconds: Double
    let rawWidth: Int
    let rawHeight: Int
    let rotationDegrees: Int
    let calibrationRevision: String?
    let outcome: String
    var imageWidth: Int { rotationDegrees % 180 == 0 ? rawWidth : rawHeight }
    var imageHeight: Int { rotationDegrees % 180 == 0 ? rawHeight : rawWidth }
}

/// One bounded road prediction shared by preview, sign eligibility and silent diagnostics.
/// Preview visibility does not control sign-context availability.
final class IntelRoadPreviewRuntime: DriveVideoFrameConsumer, @unchecked Sendable {
    private let lock = NSLock()
    private let calibrationStore: VisualRoadCalibrationStore
    private let queue = DispatchQueue(label: "de.youspeed.intel-road", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private var detector: IntelRoadDetector?
    private var centerTracker = IntelCenterMarkingTracker()
    private var startedLoading = false
    private var captureSessionID: String?
    private var sourceClock: CMClock?
    private var isVisible = false
    private var analysisRequired = false
    private var thermalPaused = false
    private var revision: UInt64 = 0
    private var lastStarted = -Double.infinity
    private var inFlight = false
    private var frame: IntelRoadPreviewFrame?
    private var recentFrames: [IntelRoadPreviewFrame] = []
    /// Set once before camera admission. Called on the inference queue, outside its state lock.
    var onFrame: ((IntelRoadPreviewFrame) -> Void)?
    private static let log = Logger(subsystem: "de.youspeed.SpeedConsumer", category: "intel-road")
    static let timingEnabled = ProcessInfo.processInfo.environment["YOUSPEED_INTEL_ROAD_TIMINGS"] == "1"

    init(calibrationStore: VisualRoadCalibrationStore) {
        self.calibrationStore = calibrationStore
    }

    func prepare() {
        lock.lock()
        guard !startedLoading else { lock.unlock(); return }
        startedLoading = true
        lock.unlock()
        queue.async { [self] in
            do {
                let model = try IntelRoadDetector()
                lock.lock(); detector = model; lock.unlock()
            } catch {
                Self.log.error("Road model could not load: \(String(describing: error), privacy: .private)")
            }
        }
    }

    func configure(sessionID: String?, sourceClock: CMClock?) {
        lock.lock(); defer { lock.unlock() }
        self.sourceClock = sourceClock
        guard captureSessionID != sessionID else { return }
        captureSessionID = sessionID
        invalidate()
    }

    func setVisible(_ visible: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard visible != isVisible else { return }
        isVisible = visible
        if !analysisRequired { invalidate() }
    }

    func setAnalysisRequired(_ required: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard required != analysisRequired else { return }
        analysisRequired = required
        if !isVisible { invalidate() }
    }

    private func invalidate() {
        revision &+= 1
        frame = nil
        recentFrames.removeAll(keepingCapacity: true)
        lastStarted = -.infinity
    }

    func latestFrame() -> IntelRoadPreviewFrame? {
        lock.lock(); defer { lock.unlock() }
        return frame
    }

    /// Select only evidence that existed at this sign's exposure. Keep a small history
    /// so a newer road completion cannot hide an otherwise compatible causal result.
    func geometryForSigns(_ request: RoadsideSignFrame) -> RoadsideSignGeometry? {
        let thermal = ProcessInfo.processInfo.thermalState
        guard thermal != .serious, thermal != .critical else { return nil }
        let calibration = calibrationStore.snapshot()
        guard calibration?.revision == request.calibrationRevision else { return nil }
        if let calibration, !calibration.compatible(width: request.imageWidth, height: request.imageHeight,
                orientationKey: "rear:exif:\(Self.exifOrientation(request.rotationDegrees))") { return nil }
        lock.lock(); let history = recentFrames; lock.unlock()
        return Self.causalGeometry(for: request, history: history,
            nowHostSeconds: CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())))
    }

    static func causalGeometry(for request: RoadsideSignFrame, history: [IntelRoadPreviewFrame],
                               nowHostSeconds: Double) -> RoadsideSignGeometry? {
        guard let capture = request.captureHostSeconds, capture.isFinite, capture >= 0,
              nowHostSeconds.isFinite, nowHostSeconds >= capture, let session = request.captureSessionID, !session.isEmpty else { return nil }
        let candidate = history.suffix(6).filter {
            $0.captureSessionID == session && $0.imageWidth == request.imageWidth
                && $0.imageHeight == request.imageHeight && $0.rotationDegrees == request.rotationDegrees
                && $0.calibrationRevision == request.calibrationRevision
                && $0.captureHostSeconds.isFinite && $0.completedHostSeconds.isFinite
                && $0.completedHostSeconds >= $0.captureHostSeconds && $0.completedHostSeconds <= nowHostSeconds
                && (0...0.35).contains(capture - $0.captureHostSeconds)
                && (0...0.35).contains(nowHostSeconds - $0.captureHostSeconds)
        }.max { $0.captureHostSeconds < $1.captureHostSeconds }
        // A newer causal no-road/error result invalidates older good geometry. Never
        // search past it merely to find a successful result.
        guard let frame = candidate, frame.outcome == "observed", let overlay = frame.overlay else { return nil }
        return RoadsideSignGeometry(captureSessionID: frame.captureSessionID,
            captureHostSeconds: frame.captureHostSeconds, imageWidth: frame.imageWidth,
            imageHeight: frame.imageHeight, rotationDegrees: frame.rotationDegrees,
            calibrationRevision: frame.calibrationRevision ?? "default",
            rows: overlay.outline.rows.map { RoadsideSignRoadRow(y: $0.left.y, leftX: $0.left.x, rightX: $0.right.x) },
            reliable: overlay.outline.rows.count >= 6)
    }

    private static func exifOrientation(_ rotation: Int) -> Int {
        switch rotation { case 90: return 6; case 180: return 3; case 270: return 8; default: return 1 }
    }

    func consumeVideoFrame(_ sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation) {
        let thermal = ProcessInfo.processInfo.thermalState
        let paused = thermal == .serious || thermal == .critical
        lock.lock()
        let changed = paused != thermalPaused
        if changed { thermalPaused = paused; invalidate() }
        lock.unlock()
        if changed { Self.log.notice("thermal_paused=\(paused)") }
        guard !paused, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let rotation: Int
        switch orientation {
        case .up: rotation = 0
        case .right: rotation = 90
        case .down: rotation = 180
        case .left: rotation = 270
        default: return
        }
        lock.lock()
        guard (isVisible || analysisRequired), !inFlight, let detector,
              let sessionID = captureSessionID, let sourceClock else { lock.unlock(); return }
        let hostClock = CMClockGetHostTimeClock()
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let capture = CMTimeGetSeconds(CMSyncConvertTime(timestamp, from: sourceClock, to: hostClock))
        let age = CMTimeGetSeconds(CMClockGetTime(hostClock)) - capture
        guard (0..<0.2).contains(age), capture - lastStarted >= 0.19 else { lock.unlock(); return }
        lastStarted = capture
        inFlight = true
        let admittedRevision = revision
        lock.unlock()

        let rawWidth = CVPixelBufferGetWidth(pixel), rawHeight = CVPixelBufferGetHeight(pixel)
        let rotated = rotation % 180 != 0
        let width = rotated ? rawHeight : rawWidth, height = rotated ? rawWidth : rawHeight
        let calibration = calibrationStore.snapshot().flatMap {
            $0.compatible(width: width, height: height, orientationKey: "rear:exif:\(orientation.rawValue)") ? $0 : nil
        }
        queue.async { [self] in
            defer { lock.lock(); inFlight = false; lock.unlock() }
            var overlay: IntelRoadOverlay?
            var outcome = "no_road"
            do {
                if let detected = try detector.overlay(in: CIImage(cvPixelBuffer: pixel),
                        orientation: orientation, calibration: calibration) {
                    let scope = "\(sessionID):\(rawWidth)x\(rawHeight):\(rotation):\(calibration?.revision ?? "default"):\(admittedRevision)"
                    overlay = IntelRoadOverlay(outline: detected.outline,
                        centerMarkings: centerTracker.update(detected.centerMarkings,
                            capturedAtSeconds: capture, scopeKey: scope))
                    outcome = "observed"
                } else { centerTracker.reset() }
            } catch {
                centerTracker.reset()
                outcome = "inference_error"
                Self.log.error("Road mask inference failed: \(String(describing: error), privacy: .private)")
            }
            let completed = CMTimeGetSeconds(CMClockGetTime(hostClock))
            let elapsed = completed - capture
            let withinBudget = (0...IntelRoadDetector.budgetSeconds).contains(elapsed)
            if !withinBudget { overlay = nil; outcome = "deadline_exceeded"; centerTracker.reset() }
            if Self.timingEnabled {
                Self.log.notice("capture=\(capture, format: .fixed(precision: 6)) road_ms=\(elapsed * 1000) within_budget=\(withinBudget) road=\(overlay != nil) center_segments=\(overlay?.centerMarkings.count ?? 0)")
            }
            let result = IntelRoadPreviewFrame(overlay: overlay, captureSessionID: sessionID,
                captureHostSeconds: capture, completedHostSeconds: completed, rawWidth: rawWidth,
                rawHeight: rawHeight, rotationDegrees: rotation, calibrationRevision: calibration?.revision,
                outcome: outcome)
            lock.lock()
            guard revision == admittedRevision else { lock.unlock(); return }
            frame = result
            recentFrames.append(result)
            if recentFrames.count > 6 { recentFrames.removeFirst(recentFrames.count - 6) }
            lock.unlock()
            onFrame?(result)
        }
    }
}
