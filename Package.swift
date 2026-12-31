// swift-tools-version:6.0
import PackageDescription

let packageDir = Context.packageDirectory

let package = Package(
    name: "Sayso",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Phonon-2 on the Neural Engine. Pinned exactly: it links a prebuilt decoder (PhononTDT.xcframework).
        .package(url: "https://github.com/fermionresearch/phonon-coreml", exact: "1.1.1"),
    ],
    targets: [
        .target(
            name: "CSaysoCore",
            path: "core/bridge",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "Sayso",
            dependencies: [
                .product(name: "PhononCoreML", package: "phonon-coreml"),
                "CSaysoCore",
            ],
            path: "Sources",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["\(packageDir)/core/target/release/libsayso_core.a"]),
            ]
        ),
    ]
)
