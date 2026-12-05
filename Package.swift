// swift-tools-version: 6.0

import PackageDescription

var packageDependencies: [Package.Dependency] = []
var packageProducts: [Product] = [
    .library(
        name: "VaporBrowserCore",
        targets: ["VaporBrowserCore"]
    ),
]
var packageTargets: [Target] = [
    .target(
        name: "VaporBrowserCore"
    ),
    .testTarget(
        name: "VaporBrowserCoreTests",
        dependencies: ["VaporBrowserCore"]
    ),
]

#if os(macOS)
packageDependencies.append(
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.6.4")
)
packageProducts.append(
    .executable(
        name: "vapor-browser",
        targets: ["VaporBrowser"]
    )
)
packageTargets.append(
    .target(name: "VaporBrowserUI", dependencies: ["VaporBrowserCore"])
)
packageTargets.append(
    .testTarget(name: "VaporBrowserUITests", dependencies: ["VaporBrowserUI", "VaporBrowserCore"])
)
packageTargets.append(
    .executableTarget(
        name: "VaporBrowser",
        dependencies: [
            "VaporBrowserCore",
            "VaporBrowserUI",
            .product(name: "Sparkle", package: "Sparkle"),
        ]
    )
)
#endif

let package = Package(
    name: "vapor-browser",
    platforms: [
        .macOS(.v14),
    ],
    products: packageProducts,
    dependencies: packageDependencies,
    targets: packageTargets
)
