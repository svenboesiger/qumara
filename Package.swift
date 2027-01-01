// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "UjelangCore",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .watchOS(.v10),
    ],
    products: [
        .library(
            name: "UjelangCore",
            targets: ["UjelangCore"]
        ),
        .library(
            name: "UjelangDesign",
            targets: ["UjelangDesign"]
        ),
    ],
    targets: [
        .target(
            name: "UjelangCore",
            resources: [.process("Resources")]
        ),
        .target(
            name: "UjelangDesign",
            dependencies: ["UjelangCore"]
        ),
        .testTarget(
            name: "UjelangCoreTests",
            dependencies: ["UjelangCore", "UjelangDesign"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
