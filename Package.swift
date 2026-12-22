// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Sweetmac",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", exact: "1.6.0")
    ],
    targets: [
        .executableTarget(name: "Sweetmac", dependencies: [
            .product(name: "libwebp", package: "libwebp-Xcode")
        ]),
        .testTarget(name: "SweetmacTests", dependencies: ["Sweetmac"])
    ]
)
