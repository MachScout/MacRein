import CoreGraphics
import ScreenSharingCore

enum PictureSize: String, CaseIterable, Identifiable {
    case fit, actual
    var id: Self { self }
    var title: String { self == .fit ? "Fit Window" : "Actual Size" }
}

/// Where the picture is in the view, from its top left corner.
struct Viewport: Equatable {
    var view = CGSize.zero
    var screen = FramebufferSize(width: 0, height: 0)
    /// Pixels in a point of this Mac's display.
    var pixels: CGFloat = 2
    var size = PictureSize.fit
    /// The pointer. A picture that is larger than the view moves with it, so
    /// that each edge can be reached.
    var pointer = CGPoint.zero

    var isEmpty: Bool { screen.width <= 0 || screen.height <= 0 || view.width <= 0 || view.height <= 0 }

    /// Points for a pixel of the other screen.
    var scale: CGFloat {
        guard !isEmpty else { return 1 }
        return switch size {
        case .fit: min(view.width / CGFloat(screen.width), view.height / CGFloat(screen.height))
        case .actual: 1 / pixels
        }
    }

    var picture: CGRect {
        guard !isEmpty else { return .zero }
        let whole = CGSize(width: CGFloat(screen.width) * scale, height: CGFloat(screen.height) * scale)
        func origin(_ whole: CGFloat, _ view: CGFloat, _ pointer: CGFloat) -> CGFloat {
            whole <= view ? (view - whole) / 2 : (view - whole) * min(1, max(0, pointer / view))
        }
        return CGRect(
            origin: CGPoint(x: origin(whole.width, view.width, pointer.x), y: origin(whole.height, view.height, pointer.y)),
            size: whole)
    }

    /// The pixel under a point. A point beside the picture gives the nearest one.
    func pixel(at point: CGPoint) -> (x: UInt16, y: UInt16)? {
        guard !isEmpty else { return nil }
        let picture = picture
        func pixel(_ at: CGFloat, _ count: Int) -> UInt16 { UInt16(clamping: min(count - 1, max(0, Int((at / scale).rounded(.down))))) }
        return (pixel(point.x - picture.minX, screen.width), pixel(point.y - picture.minY, screen.height))
    }
}
