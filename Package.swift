// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sweetmac",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", exact: "1.6.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5"),
    ],
    targets: [
        .executableTarget(name: "Sweetmac", dependencies: [
            "Dictation",
            .product(name: "libwebp", package: "libwebp-Xcode")
        ]),
        .target(name: "Dictation", dependencies: [
            .product(name: "GRDB", package: "GRDB.swift"),
            .product(name: "FluidAudio", package: "FluidAudio"),
            "llama",
        ], swiftSettings: [.swiftLanguageMode(.v6)]),
        // llama.cpp, which runs the S1-mini cleanup model.
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b10809/llama-b10809-xcframework.zip",
            checksum: "d6813b3b6c73728a19f0bc0d1d7cea04ccdb07f9583c1d930c0b38af2377606d"
        ),
        .systemLibrary(name: "CBzip2"),
        .target(name: "FolderPeek", dependencies: ["CBzip2"],
                swiftSettings: [.unsafeFlags(["-application-extension"])]),
        .executableTarget(
            name: "FolderPeekPreview", dependencies: ["FolderPeek"],
            exclude: ["Info.plist", "FolderPeek.entitlements", "embed.sh"],
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
                                            "-Xlinker", "-application_extension"])]
        ),
        .testTarget(name: "SweetmacTests", dependencies: ["Sweetmac"]),
        .testTarget(name: "FolderPeekTests", dependencies: ["FolderPeek"]),
        .testTarget(name: "DictationTests", dependencies: ["Dictation"],
                    swiftSettings: [.swiftLanguageMode(.v6)])
    ],
    // The app itself predates Swift 6 checking; only Dictation was written for it.
    swiftLanguageModes: [.v5]
)
