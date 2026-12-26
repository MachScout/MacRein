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
        .testTarget(
            name: "ScreenSharingCoreTests",
            dependencies: [
                "ScreenSharingCore",
                .product(name: "BigInt", package: "BigInt"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "RFBTransport", package: "rootshell-vnc"),
                .product(name: "RFBProtocol", package: "rootshell-vnc"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
