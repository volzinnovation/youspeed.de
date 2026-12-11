import CoreGraphics
import CoreImage
import ImageIO

/// Selects exactly one right-side D4 input in upright source coordinates.
/// The model tensor stays 1024 square; moving/shrinking this source window
/// changes image coverage, not the fixed model's operation count.
struct TrafficSignRoadsideWindow {
    let countryCode: String?
    let calibration: VisualRoadCalibration?
    var guidance: RoadsideSignGuidance? = nil

    var drivesOnLeft: Bool {
        switch countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "GB", "GBR", "UK": return true
        default: return false
        }
    }

    static func defaultBounds(width: Int, height: Int) -> CGRect {
        precondition(width > 0 && height > 0)
        let g = RoadsideSignGuidance.defaultWindow(width: width, height: height)
        return pixelBounds(width: width, height: height, left: g.left, top: g.top, right: g.right, bottom: g.bottom)
    }

    func bounds(width: Int, height: Int) -> CGRect {
        precondition(width > 0 && height > 0)
        let fallback = Self.defaultBounds(width: width, height: height)
        guard let g = guidance, g.source != "default",
              [g.detectorLeft,g.detectorRight,g.detectorTop,g.detectorBottom].allSatisfy(\.isFinite),
              g.detectorLeft >= 0, g.detectorRight <= 1, g.detectorLeft < g.detectorRight,
              g.detectorTop >= 0, g.detectorBottom <= 1, g.detectorTop < g.detectorBottom else { return fallback }
        return Self.pixelBounds(width: width, height: height, left: g.detectorLeft,
            top: g.detectorTop, right: g.detectorRight, bottom: g.detectorBottom)
    }

    private static func pixelBounds(width: Int, height: Int, left: Double, top: Double,
                                    right: Double, bottom: Double) -> CGRect {
        // Enclose the requested crop, suppressing only floating-point roundoff at integer pixels.
        let x0 = Int(floor(left * Double(width) + 1e-8))
        let x1 = Int(ceil(right * Double(width) - 1e-8))
        let y0 = Int(floor(top * Double(height) + 1e-8))
        let y1 = Int(ceil(bottom * Double(height) - 1e-8))
        return CGRect(x: x0, y: height - y1, width: x1 - x0, height: y1 - y0)
    }

    func normalizedBounds(width: Int, height: Int) -> CGRect {
        let window = bounds(width: width, height: height)
        return CGRect(x: window.minX / Double(width), y: 1 - window.maxY / Double(height),
                      width: window.width / Double(width), height: window.height / Double(height))
    }
}

/// A detector crop is not the camera's field of view. Missing observations near an
/// internal crop edge cannot establish that the physical sign has been passed.
struct TrafficSignCropObservation {
    let box: CGRect // Upright, full-source normalized coordinates, top-left origin.
    let capturedAtMs: Double
}

/// Shadow fusion IDs may differ from physical track IDs and may retain A while
/// queuing B. Keep only the active passage and current candidate associations.
struct TrafficSignPassageCropAssociation {
    private var physicalByPassage: [String: String] = [:]

    mutating func reset() { physicalByPassage.removeAll(keepingCapacity: true) }

    func physicalTrackID(activePassageTrackID: String?, liveAdmissionTrackID: String?) -> String? {
        if let activePassageTrackID { return physicalByPassage[activePassageTrackID] }
        return liveAdmissionTrackID
    }

    /// True means an active fusion identity was rebound to a different or unknown
    /// physical panel. A partial crop cannot turn that change into passage evidence.
    @discardableResult
    mutating func record(passageTrackID: String?, physicalTrackID: String?,
                         activePassageTrackID: String?) -> Bool {
        let identityChanged = passageTrackID != nil && passageTrackID == activePassageTrackID
            && passageTrackID.flatMap { physicalByPassage[$0] }.map { $0 != physicalTrackID } == true
        let keep = Set([activePassageTrackID, passageTrackID].compactMap { $0 })
        physicalByPassage = physicalByPassage.filter { keep.contains($0.key) }
        if let passageTrackID {
            if let physicalTrackID { physicalByPassage[passageTrackID] = physicalTrackID }
            else { physicalByPassage.removeValue(forKey: passageTrackID) }
        }
        return identityChanged
    }
}

enum TrafficSignROICensor {
    static func hasInternalBoundary(_ roi: CGRect) -> Bool {
        roi.minX > 0.000001 || roi.maxX < 0.999999
            || roi.minY > 0.000001 || roi.maxY < 0.999999
    }

    static func lossIsCensored(samples: [TrafficSignCropObservation], currentAtMs: Double, roi: CGRect) -> Bool {
        guard [roi.minX, roi.maxX, roi.minY, roi.maxY].allSatisfy(\.isFinite),
              roi.width > 0, roi.height > 0, roi.minX >= 0, roi.minY >= 0,
              roi.maxX <= 1.000001, roi.maxY <= 1.000001 else { return true }
        guard hasInternalBoundary(roi) else { return false }
        guard let last = samples.last, currentAtMs.isFinite, last.capturedAtMs.isFinite,
              [last.box.minX, last.box.maxX, last.box.minY, last.box.maxY].allSatisfy(\.isFinite),
              last.box.width > 0, last.box.height > 0, currentAtMs >= last.capturedAtMs else { return true }
        // Bounded detector-box uncertainty only controls cancellation, never admission.
        let marginX = max(0.01, min(0.04, last.box.width / 2))
        let marginY = max(0.01, min(0.04, last.box.height / 2))
        func crossesInternalEdge(_ box: CGRect) -> Bool {
            (roi.minX > 0.000001 && box.minX <= roi.minX + marginX)
                || (roi.maxX < 0.999999 && box.maxX >= roi.maxX - marginX)
                || (roi.minY > 0.000001 && box.minY <= roi.minY + marginY)
                || (roi.maxY < 0.999999 && box.maxY >= roi.maxY - marginY)
        }
        if crossesInternalEdge(last.box) { return true }
        let gap = (currentAtMs - last.capturedAtMs) / 1000
        // Unobserved stale geometry cannot establish a loss inside this crop.
        guard gap <= 0.5 else { return true }
        guard samples.count >= 2 else { return false }
        let previous = samples[samples.count - 2]
        let interval = (last.capturedAtMs - previous.capturedAtMs) / 1000
        guard interval.isFinite, interval > 0, interval <= 0.5,
              [previous.box.minX, previous.box.maxX, previous.box.minY, previous.box.maxY].allSatisfy(\.isFinite) else { return false }
        func predicted(_ current: CGFloat, _ earlier: CGFloat) -> CGFloat {
            current + max(-0.9, min(0.9, (current - earlier) / interval)) * gap
        }
        let left = predicted(last.box.minX, previous.box.minX)
        let right = predicted(last.box.maxX, previous.box.maxX)
        let top = predicted(last.box.minY, previous.box.minY)
        let bottom = predicted(last.box.maxY, previous.box.maxY)
        guard right > left, bottom > top else { return true }
        return crossesInternalEdge(CGRect(x: left, y: top, width: right - left, height: bottom - top))
    }
}

/// Centered letterbox for the upright camera frame.
struct TrafficSignDetectorGeometry {
    static let size = 1024
    let sourceWidth: Int
    let sourceHeight: Int
    var sourceWindow: CGRect? = nil

    var window: CGRect { sourceWindow ?? CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight) }
    var scale: Double { Double(Self.size) / max(Double(window.width), Double(window.height)) }
    var scaledWidth: Double { Double(window.width) * scale }
    var scaledHeight: Double { Double(window.height) * scale }
    var left: Double { (Double(Self.size) - scaledWidth) / 2 }
    var bottom: Double { (Double(Self.size) - scaledHeight) / 2 }

    /// Vision boxes use a bottom-left origin. Intersect with the image before
    /// normalizing to its extent so padding cannot produce a source proposal.
    func sourceRegion(for detectorRegion: CGRect) -> CGRect? {
        let content = CGRect(x: left, y: bottom, width: scaledWidth, height: scaledHeight)
        let pixels = detectorRegion.applying(CGAffineTransform(
            scaleX: CGFloat(Self.size), y: CGFloat(Self.size)))
        let clipped = pixels.intersection(content)
        guard !clipped.isEmpty else { return nil }
        return CGRect(x: (window.minX + (clipped.minX - content.minX) / content.width * window.width) / Double(sourceWidth),
                      y: (window.minY + (clipped.minY - content.minY) / content.height * window.height) / Double(sourceHeight),
                      width: clipped.width / content.width * window.width / Double(sourceWidth),
                      height: clipped.height / content.height * window.height / Double(sourceHeight))
    }

    /// Enforce one live D4 pass at the engine boundary, including callers that
    /// have no calibration/window supplier. Legacy non-live paths retain their contract.
    static func inferenceWindows(width: Int, height: Int, live: Bool, usesGermanD4: Bool,
                                 usesTwoDetectorWindows: Bool, roadside: TrafficSignRoadsideWindow?) -> [CGRect] {
        precondition(width > 0 && height > 0)
        if live && usesGermanD4 {
            return [roadside?.bounds(width: width, height: height)
                ?? TrafficSignRoadsideWindow.defaultBounds(width: width, height: height)]
        }
        if usesTwoDetectorWindows { return twoEdgeWindows(width: width, height: height) }
        return [CGRect(x: 0, y: 0, width: width, height: height)]
    }

    static func twoEdgeWindows(width: Int, height: Int) -> [CGRect] {
        precondition(width > 0 && height > 0)
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        guard width > height else { return [whole] }
        let edges = [CGRect(x: 0, y: 0, width: height, height: height),
                     CGRect(x: width - height, y: 0, width: height, height: height)]
        return width > 2 * height ? edges + [whole] : edges
    }
}

struct TrafficSignDetectorInput {
    let image: CGImage
    let uprightSource: CIImage
    let geometry: TrafficSignDetectorGeometry

    init(source: CIImage, orientation: CGImagePropertyOrientation, context: CIContext,
         window: CGRect? = nil) throws {
        uprightSource = Self.upright(source: source, orientation: orientation)
        let extent = uprightSource.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else {
            throw TrafficSignRuntimeUnavailability(code: .inferenceFailed, detail: "Invalid TSR image dimensions.")
        }
        if let window, window.isEmpty || !extent.contains(window) {
            throw TrafficSignRuntimeUnavailability(code: .inferenceFailed, detail: "Invalid TSR detector window.")
        }
        geometry = TrafficSignDetectorGeometry(sourceWidth: Int(extent.width), sourceHeight: Int(extent.height),
                                               sourceWindow: window)
        let square = CGRect(x: 0, y: 0, width: TrafficSignDetectorGeometry.size, height: TrafficSignDetectorGeometry.size)
        let scaled = uprightSource.cropped(to: geometry.window)
            .transformed(by: CGAffineTransform(translationX: -geometry.window.minX, y: -geometry.window.minY))
            .transformed(by: CGAffineTransform(scaleX: geometry.scale, y: geometry.scale))
            .transformed(by: CGAffineTransform(translationX: geometry.left, y: geometry.bottom))
        let gray = CGFloat(114.0 / 255.0)
        let background = CIImage(color: CIColor(red: gray, green: gray, blue: gray)).cropped(to: square)
        guard let rendered = context.createCGImage(scaled.composited(over: background), from: square) else {
            throw TrafficSignRuntimeUnavailability(code: .inferenceFailed, detail: "The TSR detector image could not be rendered.")
        }
        image = rendered
    }

    static func upright(source: CIImage, orientation: CGImagePropertyOrientation) -> CIImage {
        let oriented = source.oriented(forExifOrientation: Int32(orientation.rawValue))
        return oriented.transformed(by: CGAffineTransform(
            translationX: -oriented.extent.minX, y: -oriented.extent.minY))
    }
}
