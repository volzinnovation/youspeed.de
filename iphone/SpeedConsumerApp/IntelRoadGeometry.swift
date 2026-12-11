import Foundation

/// The model sees the complete upright image width at its native aspect ratio.
struct IntelRoadCrop {
    static let width = 896
    static let height = 512
    let scale: CGFloat
    let scaledHeight: CGFloat
    let top: CGFloat
    let roadRows: Range<Int>

    init(sourceSize: CGSize, horizon: Double, roadBottomY: Double = VisualRoadCalibration.defaultRoadBottomY) {
        let width = CGFloat(Self.width)
        let height = CGFloat(Self.height)
        scale = width / sourceSize.width
        scaledHeight = sourceSize.height * scale
        let overflow = scaledHeight - height
        let desiredTop = (scaledHeight * horizon - height * 0.42).rounded()
        // A short frame is padded. A tall frame is cropped without stretching.
        top = min(max(desiredTop, min(0, overflow)), max(0, overflow))
        let first = min(Int(height), max(0, Int(ceil(scaledHeight * horizon - top))))
        let bottom = roadBottomY.isFinite ? min(1, max(horizon + 0.05, roadBottomY)) : VisualRoadCalibration.defaultRoadBottomY
        let end = max(first, min(Int(height), Int(floor(scaledHeight * bottom - top))))
        roadRows = first..<end
    }

    /// Model-space location of the lower image region, independent of padding.
    var lowerCleanupStartY: Double { (Double(scaledHeight) * 0.70 - Double(top)) / Double(Self.height - 1) }

    var bottomTranslation: CGFloat {
        CGFloat(Self.height) - scaledHeight + top
    }

    func sourcePoint(_ point: LanePoint) -> LanePoint {
        let modelY = point.y * Double(Self.height - 1) + 0.5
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
        var previousMiddle: Double?
        func endSegment() {
            if segment.count >= 4 { segments.append(segment) }
            segment = []
            previousX = nil
            previousMiddle = nil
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
                if let previousX, let previousMiddle,
                   abs(Double(candidate-previousX)-(middle-previousMiddle)) > max(2,Double(width)*0.008) {
                    // Transverse hatch marks can have high paint probability.
                    // Keep road curvature, but break paint moving across its corridor.
                    endSegment()
                }
                if let previousX, abs(candidate - previousX) > width / 32 { endSegment() }
                segment.append(LanePoint(x: (Double(candidate) + 0.5) / Double(width),
                                         y: Double(y) / Double(height - 1)))
                previousX = candidate
                previousMiddle = middle
            }
        }
        endSegment()
        return segments
    }
}

/// Exposure-relative paint contrast. Semantic paint evidence and narrow-run checks
/// remain mandatory; a bright surface alone never creates a marking.
enum IntelPaintContrast {
    static func luma(red: Int, green: Int, blue: Int) -> Double {
        Double(54 * red + 183 * green + 19 * blue) / 256
    }
    static func qualifies(probability: Double, red: Int, green: Int, blue: Int,
                          adjacentRoadLuma: [Double]) -> Bool {
        guard probability.isFinite, probability >= 0.52,
              [red,green,blue].allSatisfy({ (0...255).contains($0) }) else { return false }
        let brightness = luma(red:red,green:green,blue:blue)
        let background = adjacentRoadLuma.filter { $0.isFinite && (0...255).contains($0) }.sorted()
        guard brightness >= 32, background.count >= 2,
              Double(max(red,green,blue)-min(red,green,blue)) <= max(27, brightness * 0.25) else { return false }
        let median = background[background.count / 2]
        return brightness - median >= max(8, median * 0.08)
    }
}

/// A short-memory visual smoother. It never keeps old segments alive when the
/// current mask lacks them, and never moves a point more than 0.008 image widths.
struct IntelCenterMarkingTracker {
    private var previous: [[LanePoint]] = []
    private var timestamp: Double?
    private var scope: String?
    mutating func reset() { previous = []; timestamp = nil; scope = nil }
    mutating func update(_ segments: [[LanePoint]], capturedAtSeconds: Double, scopeKey: String) -> [[LanePoint]] {
        guard capturedAtSeconds.isFinite, !scopeKey.isEmpty else { reset(); return [] }
        let current = segments.filter { $0.count >= 4 && $0.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) } }
        let fresh = scope == scopeKey && timestamp.map { capturedAtSeconds > $0 && capturedAtSeconds - $0 <= 0.35 } == true
        defer { timestamp = capturedAtSeconds; scope = scopeKey }
        guard !current.isEmpty, fresh else { previous = current; return current }
        let oldPoints = previous.flatMap { $0 }
        let smoothed = current.map { segment in
            segment.map { point -> LanePoint in
                let close = oldPoints.filter { abs($0.y-point.y) <= 0.012 && abs($0.x-point.x) <= 0.035 }
                guard let old = close.min(by: { abs($0.y-point.y)+abs($0.x-point.x) < abs($1.y-point.y)+abs($1.x-point.x) }) else { return point }
                let correction = min(0.008,max(-0.008,0.35*(old.x-point.x)))
                return LanePoint(x:point.x+correction,y:point.y)
            }
        }
        previous = smoothed
        return smoothed
    }
}
