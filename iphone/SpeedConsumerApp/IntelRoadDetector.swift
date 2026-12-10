import AVFoundation
import CoreImage
import CoreML
import CoreVideo
import ImageIO
import OSLog

/// The model sees the complete upright image width at its native aspect ratio.
struct IntelRoadCrop {
    let scale: CGFloat
    let scaledHeight: CGFloat
    let top: CGFloat
    let roadRows: Range<Int>

    init(sourceSize: CGSize, horizon: Double) {
        let width = CGFloat(IntelRoadDetector.width)
        let height = CGFloat(IntelRoadDetector.height)
        scale = width / sourceSize.width
        scaledHeight = sourceSize.height * scale
        let overflow = scaledHeight - height
        let desiredTop = (scaledHeight * horizon - height * 0.42).rounded()
        // A short frame is padded. A tall frame is cropped without stretching.
        top = min(max(desiredTop, min(0, overflow)), max(0, overflow))
        let first = min(Int(height), max(0, Int(ceil(scaledHeight * horizon - top))))
        let end = max(first, min(Int(height), Int(floor(scaledHeight - top))))
        roadRows = first..<end
    }

    var bottomTranslation: CGFloat {
        CGFloat(IntelRoadDetector.height) - scaledHeight + top
    }

    func sourcePoint(_ point: LanePoint) -> LanePoint {
        let modelY = point.y * Double(IntelRoadDetector.height - 1) + 0.5
        return LanePoint(x: point.x, y: (top + modelY) / scaledHeight)
    }
}

struct IntelRoadOverlay: Equatable, Sendable {
    let outline: RoadMaskOutline
    let centerMarkings: [[LanePoint]]

    /// Keep consecutive observations of narrow paint runs in the middle of the road.
    /// The road mask limits the search, while the paint mask supplies every vertex.
    static func centerMarkings(
        in outline: RoadMaskOutline, width: Int, height: Int, isPaint: (Int, Int) -> Bool
    ) -> [[LanePoint]] {
        let rowStep = 4
        var segments: [[LanePoint]] = []
        var segment: [LanePoint] = []
        var previousX: Int?
        func endSegment() {
            if segment.count >= 4 { segments.append(segment) }
            segment = []
            previousX = nil
        }

        for (lower, upper) in zip(outline.rows, outline.rows.dropFirst()) {
            let first = Int((lower.left.y * Double(height - 1)).rounded())
            let last = Int((upper.left.y * Double(height - 1)).rounded())
            for y in stride(from: first, to: last, by: -rowStep) {
                let fraction = Double(first - y) / Double(first - last)
                let left = (lower.left.x + fraction * (upper.left.x - lower.left.x)) * Double(width)
                let right = (lower.right.x + fraction * (upper.right.x - lower.right.x)) * Double(width)
                let span = right - left
                guard span >= Double(width) * 0.025 else { endSegment(); continue }
                let middle = (left + right) / 2
                let end = Int(right - span * 0.25)
                var x = Int(left + span * 0.25)
                var candidate: Int?
                var bestScore = Double.infinity
                while x < end {
                    guard isPaint(x, y) else { x += 1; continue }
                    let start = x
                    repeat { x += 1 } while x < end && isPaint(x, y)
                    guard x - start < Int(Double(width) * 0.075) else { continue }
                    let center = (start + x - 1) / 2
                    let continuity = previousX.map { 0.85 * Double(abs(center - $0)) } ?? 0
                    let score = abs(Double(center) - middle) + continuity
                    if score < bestScore { bestScore = score; candidate = center }
                }
                guard let candidate else { endSegment(); continue }
                if let previousX, abs(candidate - previousX) > width / 32 { endSegment() }
                segment.append(LanePoint(x: (Double(candidate) + 0.5) / Double(width),
                                         y: Double(y) / Double(height - 1)))
                previousX = candidate
            }
        }
        endSegment()
        return segments
    }
}

final class IntelRoadDetector {
    static let width = 896
    static let height = 512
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
        let crop = IntelRoadCrop(sourceSize: extent.size, horizon: calibration?.horizonY ?? 0.42)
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
                isRoad: { x, y in values[y * rowStride + x * columnStride] > 0 }) else { return nil }

            let markings = IntelRoadOverlay.centerMarkings(in: outline, width: Self.width, height: Self.height) { x, y in
                // A softmax probability above 0.5 also guarantees that paint won.
                guard values[paintOffset + y * rowStride + x * columnStride] >= 0.52 else { return false }
                let pixel = pixels + y * bytesPerRow + x * 4
                let b = Int(pixel[0]), g = Int(pixel[1]), r = Int(pixel[2])
                return max(b, g, r) - min(b, g, r) <= 27 && b + g + r >= 324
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
    let rawWidth: Int
    let rawHeight: Int
    let rotationDegrees: Int
}

/// Runs one road prediction at a time for the visible Dashcam preview.
final class IntelRoadPreviewRuntime: DriveVideoFrameConsumer, @unchecked Sendable {
    private let lock = NSLock()
    private let calibrationStore: VisualRoadCalibrationStore
    private let queue = DispatchQueue(label: "de.youspeed.intel-road", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private var detector: IntelRoadDetector?
    private var startedLoading = false
    private var captureSessionID: String?
    private var sourceClock: CMClock?
    private var isVisible = false
    private var revision: UInt64 = 0
    private var lastStarted = -Double.infinity
    private var inFlight = false
    private var frame: IntelRoadPreviewFrame?
    private static let log = Logger(subsystem: "de.youspeed.SpeedConsumer", category: "intel-road")
    static let timingEnabled = ProcessInfo.processInfo.environment["YOUSPEED_INTEL_ROAD_TIMINGS"] == "1"

    init(calibrationStore: VisualRoadCalibrationStore) {
        self.calibrationStore = calibrationStore
    }

    /// Model loading can take longer than a frame deadline. Admit frames only after it succeeds.
    func prepare() {
        lock.lock()
        guard !startedLoading else { lock.unlock(); return }
        startedLoading = true
        lock.unlock()
        queue.async { [self] in
            do {
                let model = try IntelRoadDetector()
                lock.lock()
                detector = model
                lock.unlock()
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
        invalidate()
    }

    private func invalidate() {
        revision &+= 1
        frame = nil
        lastStarted = -.infinity
    }

    func latestFrame() -> IntelRoadPreviewFrame? {
        lock.lock(); defer { lock.unlock() }
        return frame
    }

    func consumeVideoFrame(_ sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation) {
        let thermal = ProcessInfo.processInfo.thermalState
        guard thermal != .serious, thermal != .critical,
              let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let rotation: Int
        switch orientation {
        case .up: rotation = 0
        case .right: rotation = 90
        case .down: rotation = 180
        case .left: rotation = 270
        default: return
        }

        lock.lock()
        guard isVisible, !inFlight, let detector, let sessionID = captureSessionID, let sourceClock else {
            lock.unlock()
            return
        }
        let hostClock = CMClockGetHostTimeClock()
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let capture = CMTimeGetSeconds(CMSyncConvertTime(timestamp, from: sourceClock, to: hostClock))
        let age = CMTimeGetSeconds(CMClockGetTime(hostClock)) - capture
        guard (0..<1.5).contains(age), capture - lastStarted >= 0.19 else {
            lock.unlock()
            return
        }
        lastStarted = capture
        inFlight = true
        let admittedRevision = revision
        lock.unlock()

        let rawWidth = CVPixelBufferGetWidth(pixel), rawHeight = CVPixelBufferGetHeight(pixel)
        let rotated = rotation % 180 != 0
        let width = rotated ? rawHeight : rawWidth
        let height = rotated ? rawWidth : rawHeight
        let calibration = calibrationStore.snapshot().flatMap {
            $0.compatible(width: width, height: height, orientationKey: "rear:exif:\(orientation.rawValue)") ? $0 : nil
        }
        queue.async { [self] in
            defer {
                lock.lock()
                inFlight = false
                lock.unlock()
            }
            do {
                let overlay = try detector.overlay(in: CIImage(cvPixelBuffer: pixel),
                                                          orientation: orientation, calibration: calibration)
                let elapsed = CMTimeGetSeconds(CMClockGetTime(hostClock)) - capture
                let withinBudget = (0...IntelRoadDetector.budgetSeconds).contains(elapsed)
                if Self.timingEnabled {
                    Self.log.notice("capture=\(capture, format: .fixed(precision: 6)) road_ms=\(elapsed * 1000) within_budget=\(withinBudget) road=\(overlay != nil) center_segments=\(overlay?.centerMarkings.count ?? 0)")
                }
                lock.lock(); defer { lock.unlock() }
                guard revision == admittedRevision else { return }
                frame = withinBudget ? IntelRoadPreviewFrame(overlay: overlay, captureSessionID: sessionID,
                    captureHostSeconds: capture, rawWidth: rawWidth, rawHeight: rawHeight, rotationDegrees: rotation) : nil
            } catch {
                Self.log.error("Road mask inference failed: \(String(describing: error), privacy: .private)")
            }
        }
    }
}
