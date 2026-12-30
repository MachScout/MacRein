// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "MacRein",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "macrein", targets: ["macrein"])
    ],
    dependencies: [
        .package(path: "Vendor/rootshell-vnc"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0"),
        // The last version whose DequeModule, a part of swift-nio, needs no libswiftCompatibilitySpan.dylib. macOS 15
        // does not have that library. It can go when macOS 15 is no longer supported, or when release.sh finds no
        // such library without it. See also scripts/release-flags.sh.
        .package(url: "https://github.com/apple/swift-collections.git", exact: "1.3.0"),
        // For the SRP server of the tests; the vendored library uses it already.
        .package(url: "https://github.com/attaswift/BigInt.git", from: "5.3.0"),
    ],
    targets: [
        .target(
            name: "ScreenSharingCore",
            dependencies: [
                .product(name: "rootshellVNC", package: "rootshell-vnc"),
                .product(name: "RFBProtocol", package: "rootshell-vnc"),
                .product(name: "RFBTransport", package: "rootshell-vnc"),
                .product(name: "MCP", package: "swift-sdk"),
            ]),
        .executableTarget(
            name: "macrein",
            dependencies: [
                "ScreenSharingCore",
                .product(name: "MCP", package: "swift-sdk"),
            ]),
        // scripts/build-app.sh puts it into a bundle.
        .executableTarget(
            name: "MacReinApp",
            dependencies: [
                "ScreenSharingCore",
                .product(name: "rootshellVNC", package: "rootshell-vnc"),
                .product(name: "RFBProtocol", package: "rootshell-vnc"),
            ]),
        // The pretended Mac in it is a link to that of the other tests.
        .testTarget(
            name: "MacReinAppTests",
            dependencies: [
                "MacReinApp", "ScreenSharingCore",
                .product(name: "BigInt", package: "BigInt"),
                .product(name: "RFBTransport", package: "rootshell-vnc"),
                .product(name: "RFBProtocol", package: "rootshell-vnc"),
            ]),
        .testTarget(
            name: "ScreenSharingCoreTests",
            dependencies: [
                "ScreenSharingCore",
                .product(name: "BigInt", package: "BigInt"),
                // Not used. SwiftPM warns about a dependency that no target names.
                .product(name: "DequeModule", package: "swift-collections"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "rootshellVNC", package: "rootshell-vnc"),
                .product(name: "RFBTransport", package: "rootshell-vnc"),
                .product(name: "RFBProtocol", package: "rootshell-vnc"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
