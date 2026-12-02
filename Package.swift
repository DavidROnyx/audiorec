// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AudioRec",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "AudioRec", targets: ["AudioRec"])
    ],
    targets: [
        .executableTarget(
            name: "AudioRec",
            path: "Sources/AudioRec"
        )
    ]
)
