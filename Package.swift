// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Vigil",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "vigil", targets: ["vigil"]),
        .executable(name: "VigilMenuBar", targets: ["VigilMenuBar"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMajor(from: "2.9.1"))
    ],
    targets: [
        .target(name: "VigilIdentifiers"),
        .target(
            name: "VigilCore",
            dependencies: ["VigilIdentifiers"]
        ),
        .target(name: "KeyboardBacklightBridge"),
        .executableTarget(
            name: "vigil",
            dependencies: ["KeyboardBacklightBridge", "VigilIdentifiers", "VigilCore"]
        ),
        .executableTarget(
            name: "VigilMenuBar",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                "VigilIdentifiers",
                "VigilCore"
            ]
        ),
        .testTarget(
            name: "VigilTests",
            dependencies: ["VigilIdentifiers", "VigilCore"]
        )
    ]
)
