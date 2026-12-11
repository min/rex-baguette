// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "rex-baguette",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "rex-baguette-stream", targets: ["rex-baguette-stream"]),
    ],
    targets: [
        .target(
            name: "RexBaguetteCore",
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "rex-baguette-stream",
            dependencies: ["RexBaguetteCore"]
        ),
        .testTarget(
            name: "RexBaguetteTests",
            dependencies: ["RexBaguetteCore", "rex-baguette-stream"]
        ),
    ]
)
