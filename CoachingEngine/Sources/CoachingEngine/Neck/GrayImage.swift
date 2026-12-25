import Foundation

/// A point in image pixels, origin at the top-left corner, `y` pointing down.
public struct ImagePoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    static func + (a: ImagePoint, b: ImagePoint) -> ImagePoint { .init(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: ImagePoint, b: ImagePoint) -> ImagePoint { .init(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: ImagePoint, k: Double) -> ImagePoint { .init(x: a.x * k, y: a.y * k) }
    func dot(_ b: ImagePoint) -> Double { x * b.x + y * b.y }
    var length: Double { (x * x + y * y).squareRoot() }
}

/// An in-memory 8-bit luminance image. Exists only for the duration of one
/// analysis and is never persisted.
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    /// Row-major, `width * height` bytes, no row padding.
    public let pixels: [UInt8]

    /// Returns `nil` when the byte count does not match the dimensions.
    public init?(width: Int, height: Int, pixels: [UInt8]) {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    private init(uncheckedWidth width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Halves both dimensions with a 2x2 box filter.
    func halved() -> GrayImage {
        let w = width / 2, h = height / 2
        guard w > 0, h > 0 else { return self }
        var out = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeBufferPointer { src in
            for y in 0..<h {
                let r0 = 2 * y * width, r1 = r0 + width
                for x in 0..<w {
                    let i = 2 * x
                    let sum = Int(src[r0 + i]) + Int(src[r0 + i + 1]) + Int(src[r1 + i]) + Int(src[r1 + i + 1])
                    out[y * w + x] = UInt8((sum + 2) / 4)
                }
            }
        }
        return GrayImage(uncheckedWidth: w, height: h, pixels: out)
    }
}
