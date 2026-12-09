import CoreGraphics
import CoreImage

enum TrafficSignClassifierInput {
    static let size = 224
    static let preprocessingVersion = "crop-fit-letterbox-rgb-224-min-aspect-0.8-v1"
    static let resizeMode = "scale_fit_letterbox"
    static let s1ComponentID = "streetshots-s1-de96"
    static let s1Size = 96
    static let s1PreprocessingVersion = "crop-fill-rgb-96-min-aspect-0.8-v1"

    /// Vision boxes have a bottom-left origin. Check the tight box in source pixels.
    static func sourceCrop(for box: CGRect, in extent: CGRect) -> CGRect? {
        let width = box.width * extent.width
        let height = box.height * extent.height
        guard width > 0, height > 0, width >= height * 0.8 else { return nil }
        return CGRect(x: extent.minX + box.minX * extent.width, y: extent.minY + box.minY * extent.height,
                      width: width, height: height)
    }

    static func image(source: CIImage, crop: CGRect, context: CIContext, usesS1: Bool = false) -> CGImage? {
        let side = usesS1 ? s1Size : size
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        let scale = square.width / max(crop.width, crop.height)
        let scaleX = usesS1 ? square.width / crop.width : scale
        let scaleY = usesS1 ? square.height / crop.height : scale
        let left = (square.width - crop.width * scaleX) / 2
        let bottom = (square.height - crop.height * scaleY) / 2
        let scaled = source.cropped(to: crop).transformed(by: CGAffineTransform(
            a: scaleX, b: 0, c: 0, d: scaleY, tx: left - crop.minX * scaleX, ty: bottom - crop.minY * scaleY))
        let background = CIImage(color: .black).cropped(to: square)
        return context.createCGImage(scaled.composited(over: background), from: square)
    }
}
