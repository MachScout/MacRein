import Foundation
import Testing
import rootshellVNC

@Suite struct LibraryTextTests {
    // The accessor that SwiftPM makes for resources ends the program when the bundle is not next to it.
    @Test func textsNeedNoBundle() throws {
        let built = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
        let bundles = try FileManager.default.contentsOfDirectory(atPath: built.path).filter { $0.hasSuffix("rootshellVNC.bundle") }
        #expect(bundles.isEmpty)
        #expect(VNCError.notConnected.errorDescription == "Not connected to a VNC server")
        #expect(VNCError.connectionFailed("x").errorDescription == "Connection failed: x")
    }
    private final class Marker {}
}
