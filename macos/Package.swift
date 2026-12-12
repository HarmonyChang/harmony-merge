// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HarmonyMerge",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "HarmonyMerge", targets: ["HarmonyMerge"]),
        .executable(name: "mrg", targets: ["mrg"])
    ],
    targets: [
        .systemLibrary(
            name: "HarmonyMergeCABI",
            path: "Generated/CABIHeaders"
        ),
        .systemLibrary(
            name: "HarmonyMergeUniFFIFFI",
            path: "Generated/UniFFIHeaders"
        ),
        .target(
            name: "HarmonyMergeUniFFI",
            dependencies: ["HarmonyMergeUniFFIFFI"],
            path: "Generated/UniFFISwift",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "HarmonyMerge",
            dependencies: [
                "HarmonyMergeCABI",
                "HarmonyMergeUniFFI"
            ],
            path: "Sources/HarmonyMerge",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .unsafeFlags(["-L", "Generated/Lib"]),
                .linkedLibrary("harmony_merge_core"),
                .linkedLibrary("c++"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreText"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .executableTarget(
            name: "mrg",
            path: "Sources/mrg",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
