import Foundation

/// Converts between image pixels and a view that shows the whole image, centred
/// and as large as fits. Overlays and taps must share it to line up.
public struct AspectFit: Equatable, Sendable {
    private let scale: Double
    private let offset: ImagePoint

    /// Returns `nil` when either size is empty.
    public init?(imageWidth: Double, imageHeight: Double, viewWidth: Double, viewHeight: Double) {
        guard imageWidth > 0, imageHeight > 0, viewWidth > 0, viewHeight > 0 else { return nil }
        scale = min(viewWidth / imageWidth, viewHeight / imageHeight)
        offset = ImagePoint(x: (viewWidth - imageWidth * scale) / 2, y: (viewHeight - imageHeight * scale) / 2)
    }

    public func viewPoint(for imagePoint: ImagePoint) -> ImagePoint { imagePoint * scale + offset }
    public func imagePoint(at viewPoint: ImagePoint) -> ImagePoint { (viewPoint - offset) * (1 / scale) }
}
