import CoreGraphics
import Foundation

public struct PixelPoint: Equatable, Sendable {
    public let x: Int, y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }
}

public struct PixelRect: Equatable, Sendable {
    public let x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public struct FramebufferSize: Equatable, Sendable {
    public let width: Int, height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }

    /// The point as the protocol sends it, or an error when it is outside.
    public func check(_ point: PixelPoint) throws -> (x: UInt16, y: UInt16) {
        guard (0..<width).contains(point.x), (0..<height).contains(point.y),
              let x = UInt16(exactly: point.x), let y = UInt16(exactly: point.y) else {
            throw ToolError("The point \(point.x), \(point.y) is outside of the screen, \(width)×\(height).")
        }
        return (x, y)
    }

    public func check(_ region: PixelRect?) throws -> PixelRect {
        guard let region else { return PixelRect(x: 0, y: 0, width: width, height: height) }
        guard region.x >= 0, region.y >= 0, region.width > 0, region.height > 0,
              region.width <= width - region.x, region.height <= height - region.y else {
            throw ToolError(
                "The region \(region.x), \(region.y) \(region.width)×\(region.height) is not inside the screen, "
                    + "\(width)×\(height).")
        }
        return region
    }
}

/// How a screenshot lies on the screen.
public struct PictureMapping: Equatable, Sendable {
    public let region: PixelRect
    public let width: Int, height: Int

    public init(region: PixelRect, scale: Double) {
        self.region = region
        width = max(1, Int((Double(region.width) * scale).rounded()))
        height = max(1, Int((Double(region.height) * scale).rounded()))
    }

    /// The pixel of the screen under the middle of a pixel of the picture.
    public func screenPoint(forPicture point: PixelPoint) -> PixelPoint {
        func map(_ value: Int, _ from: Int, _ to: Int, _ origin: Int) -> Int {
            origin + min(to - 1, max(0, Int((Double(value) + 0.5) * Double(to) / Double(from))))
        }
        return PixelPoint(
            x: map(point.x, width, region.width, region.x),
            y: map(point.y, height, region.height, region.y))
    }
}

/// Points of a drag after its start, evenly spaced, ending exactly at the end.
func dragPath(from start: PixelPoint, to end: PixelPoint, steps: Int) -> [PixelPoint] {
    (1...max(1, steps)).map { step in
        let part = Double(step) / Double(max(1, steps))
        return PixelPoint(
            x: start.x + Int((Double(end.x - start.x) * part).rounded()),
            y: start.y + Int((Double(end.y - start.y) * part).rounded()))
    }
}
