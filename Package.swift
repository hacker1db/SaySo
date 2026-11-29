// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Sayso",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Phonon-2 on the Neural Engine. Pinned exactly: it links a prebuilt decoder (PhononTDT.xcframework).
        .package(url: "https://github.com/fermionresearch/phonon-coreml", exact: "1.1.1"),
    ],
    targets: [
        .executableTarget(
            name: "Sayso",
            dependencies: [.product(name: "PhononCoreML", package: "phonon-coreml")],
            path: "Sources",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
