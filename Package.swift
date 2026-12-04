// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "vapor-browser",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "VaporBrowserCore",
            targets: ["VaporBrowserCore"]
        ),
        .executable(
            name: "vapor-browser",
            targets: ["VaporBrowser"]
        ),
    ],
    targets: [
        .target(
            name: "VaporBrowserCore"
        ),
        .executableTarget(
            name: "VaporBrowser",
            dependencies: ["VaporBrowserCore"]
        ),
        .testTarget(
            name: "VaporBrowserCoreTests",
            dependencies: ["VaporBrowserCore"]
        ),
    ]
)
