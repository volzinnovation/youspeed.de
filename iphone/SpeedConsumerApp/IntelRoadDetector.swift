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
    func mask(in source: CIImage, orientation: CGImagePropertyOrientation) throws -> Data {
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
            var mask = Data(count: Self.width * Self.height)
            mask.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for row in 0..<Self.height {
                    for column in 0..<Self.width {
                        bytes[row * Self.width + column] =
                            marginBuffer[row * rowStride + column * columnStride] > 0 ? 255 : 0
                    }
                }
            }
            return mask
        }
    }

    private enum DetectorError: Error { case missingModel, invalidInput, invalidOutput }
}


struct IntelRoadPreviewFrame {
    let image: CGImage
    let captureSessionID: String
    let captureHostSeconds: Double
    let rawWidth: Int
    let rawHeight: Int
    let rotationDegrees: Int

    static func tintedImage(mask: Data) -> CGImage? {
        let width = IntelRoadDetector.width, height = IntelRoadDetector.height
        guard mask.count == width * height else { return nil }
        var rgba = Data(count: width * height * 4)
        rgba.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            mask.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                for index in 0..<input.count where input[index] != 0 {
                    let offset = index * 4
                    output[offset] = 8
                    output[offset + 1] = 56
                    output[offset + 2] = 32
                    output[offset + 3] = 72
                }
            }
        }
        guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
