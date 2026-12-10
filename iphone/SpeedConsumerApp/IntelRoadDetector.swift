import CoreImage
import CoreML
import CoreVideo
import ImageIO

/// Full-frame Intel road surface and lane markings in upright camera coordinates.
final class IntelRoadDetector {
    static let width = 896
    static let height = 512
    static let budgetSeconds = 0.2
    private let model: MLModel
    private let input: CVPixelBuffer
    private let features: MLDictionaryFeatureProvider
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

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
    func outline(in source: CIImage, orientation: CGImagePropertyOrientation) throws -> RoadMaskOutline? {
        let upright = source.oriented(orientation)
        let extent = upright.extent
        guard extent.width > 0, extent.height > 0 else { throw DetectorError.invalidInput }
        let inputBounds = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        let fitted = upright.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: inputBounds.width / extent.width,
                                               y: inputBounds.height / extent.height))
        context.render(fitted, to: input, bounds: inputBounds, colorSpace: colorSpace)
        let prediction = try model.prediction(from: features)
        guard let margin = prediction.featureValue(for: "roadMargin")?.multiArrayValue,
              margin.shape.map(\.intValue) == [1, 1, Self.height, Self.width],
              margin.dataType == .float32 else { throw DetectorError.invalidOutput }
        return margin.withUnsafeBufferPointer(ofType: Float.self) { marginBuffer in
            let rowStride = margin.strides[2].intValue
            let columnStride = margin.strides[3].intValue
            return RoadMaskOutline.trace(width: Self.width, height: Self.height) { x, y in
                marginBuffer[y * rowStride + x * columnStride] > 0
            }
        }
    }

    private enum DetectorError: Error { case missingModel, invalidInput, invalidOutput }
}

struct IntelRoadPreviewFrame {
    let outline: RoadMaskOutline?
    let captureSessionID: String
    let captureHostSeconds: Double
    let rawWidth: Int
    let rawHeight: Int
    let rotationDegrees: Int
}
