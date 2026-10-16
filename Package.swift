// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lowlight",
    platforms: [
        .macOS(.v15)
    ],
    targets: [
        .executableTarget(
            name: "Lowlight",
            path: "Sources/Lowlight",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "LowlightTests",
            dependencies: ["Lowlight"],
            path: "Tests/LowlightTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
