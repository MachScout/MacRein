import Testing
@testable import ScreenSharingCore

@Suite struct GeometryTests {
    let screen = FramebufferSize(width: 1920, height: 1080)

    @Test func points() throws {
        #expect(try screen.check(PixelPoint(x: 1919, y: 1079)) == (1919, 1079))
        #expect(throws: ToolError.self) { try screen.check(PixelPoint(x: 1920, y: 0)) }
        #expect(throws: ToolError.self) { try screen.check(PixelPoint(x: 0, y: 1080)) }
        #expect(throws: ToolError.self) { try FramebufferSize(width: 0, height: 0).check(PixelPoint(x: 0, y: 0)) }
    }

    @Test func regions() throws {
        #expect(try screen.check(nil) == PixelRect(x: 0, y: 0, width: 1920, height: 1080))
        let edge = PixelRect(x: 1900, y: 1000, width: 20, height: 80)
        #expect(try screen.check(edge) == edge)
        #expect(throws: ToolError.self) { try screen.check(PixelRect(x: 1900, y: 0, width: 21, height: 1)) }
        #expect(throws: ToolError.self) { try screen.check(PixelRect(x: 0, y: 0, width: .max, height: 1)) }
    }

    @Test func pictureToScreen() {
        let whole = PictureMapping(region: PixelRect(x: 0, y: 0, width: 1920, height: 1080), scale: 0.5)
        #expect(whole.width == 960 && whole.height == 540)
        #expect(whole.screenPoint(forPicture: PixelPoint(x: 0, y: 0)) == PixelPoint(x: 1, y: 1))
        #expect(whole.screenPoint(forPicture: PixelPoint(x: 959, y: 539)) == PixelPoint(x: 1919, y: 1079))

        let part = PictureMapping(region: PixelRect(x: 100, y: 200, width: 30, height: 40), scale: 1)
        #expect(part.screenPoint(forPicture: PixelPoint(x: 5, y: 6)) == PixelPoint(x: 105, y: 206))
    }

    @Test func tinyPictureKeepsAPixel() {
        let mapping = PictureMapping(region: PixelRect(x: 7, y: 8, width: 1, height: 1), scale: 0.05)
        #expect(mapping.width == 1 && mapping.height == 1)
        #expect(mapping.screenPoint(forPicture: PixelPoint(x: 0, y: 0)) == PixelPoint(x: 7, y: 8))
    }

    @Test func drag() {
        let path = dragPath(from: PixelPoint(x: 10, y: 50), to: PixelPoint(x: 0, y: 100), steps: 5)
        #expect(path.count == 5)
        #expect(path.first == PixelPoint(x: 8, y: 60))
        #expect(path.last == PixelPoint(x: 0, y: 100))
    }
}
