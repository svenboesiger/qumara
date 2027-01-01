// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "QumaraCore",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .watchOS(.v10),
    ],
    products: [
        .library(
            name: "QumaraCore",
            targets: ["QumaraCore"]
        ),
        .library(
            name: "QumaraDesign",
            targets: ["QumaraDesign"]
        ),
    ],
    targets: [
        .target(
            name: "QumaraCore",
            resources: [.process("Resources")]
        ),
        .target(
            name: "QumaraDesign",
            dependencies: ["QumaraCore"]
        ),
        .testTarget(
            name: "QumaraCoreTests",
            dependencies: ["QumaraCore", "QumaraDesign"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
